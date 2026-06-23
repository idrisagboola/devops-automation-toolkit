#!/usr/bin/env python3
"""Generate an Azure cost report using the Cost Management Query API.

Queries Azure Cost Management for actual costs over a date range, grouped by
a dimension (ResourceGroupName by default) at subscription scope, and prints a
sorted table plus an optional CSV export.

Requires:
    - azure-identity and azure-mgmt-costmanagement (see requirements.txt)
    - Credentials resolvable by DefaultAzureCredential
      (az login, a managed identity, or AZURE_CLIENT_ID/SECRET/TENANT env vars)
    - The principal needs at least the "Cost Management Reader" role on the scope

Examples:
    python azure_cost_report.py --subscription 00000000-0000-0000-0000-000000000000 --days 30
    python azure_cost_report.py -s <sub-id> --group-by ServiceName --output azure_costs.csv
"""

from __future__ import annotations

import argparse
import csv
import datetime as dt
import sys
from typing import Any

try:
    from azure.core.exceptions import ClientAuthenticationError, HttpResponseError
    from azure.identity import DefaultAzureCredential
    from azure.mgmt.costmanagement import CostManagementClient
    from azure.mgmt.costmanagement.models import (
        ExportType,
        GranularityType,
        QueryAggregation,
        QueryDataset,
        QueryDefinition,
        QueryGrouping,
        QueryTimePeriod,
        TimeframeType,
    )
except ImportError:  # pragma: no cover
    sys.stderr.write("ERROR: Azure SDKs not installed. Run 'pip install -r requirements.txt'.\n")
    sys.exit(2)


VALID_GROUP_DIMENSIONS = {
    "ResourceGroupName",
    "ServiceName",
    "ResourceLocation",
    "MeterCategory",
    "ResourceType",
}


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    """Build and parse command-line arguments."""
    parser = argparse.ArgumentParser(
        description="Generate an Azure Cost Management cost report.",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    parser.add_argument(
        "-s",
        "--subscription",
        required=True,
        help="Azure subscription ID to scope the cost query to.",
    )
    parser.add_argument(
        "--days",
        type=int,
        default=30,
        help="Look back this many days from today (ignored if --start/--end given).",
    )
    parser.add_argument("--start", help="Start date (inclusive), YYYY-MM-DD.")
    parser.add_argument("--end", help="End date (inclusive), YYYY-MM-DD.")
    parser.add_argument(
        "--group-by",
        default="ResourceGroupName",
        choices=sorted(VALID_GROUP_DIMENSIONS),
        help="Dimension to group costs by.",
    )
    parser.add_argument("--output", help="Optional path to write the report as CSV.")
    return parser.parse_args(argv)


def resolve_date_range(args: argparse.Namespace) -> tuple[dt.datetime, dt.datetime]:
    """Return (start, end) datetimes (UTC, day-aligned) from CLI args."""
    if args.start and args.end:
        start_d = dt.date.fromisoformat(args.start)
        end_d = dt.date.fromisoformat(args.end)
    elif args.start or args.end:
        raise ValueError("--start and --end must be supplied together.")
    else:
        end_d = dt.date.today()
        start_d = end_d - dt.timedelta(days=args.days)

    if start_d > end_d:
        raise ValueError("start date must not be after end date.")

    start = dt.datetime.combine(start_d, dt.time.min, tzinfo=dt.timezone.utc)
    end = dt.datetime.combine(end_d, dt.time.max, tzinfo=dt.timezone.utc)
    return start, end


def build_query(start: dt.datetime, end: dt.datetime, group_by: str) -> QueryDefinition:
    """Construct a Cost Management QueryDefinition for total cost by dimension."""
    return QueryDefinition(
        type=ExportType.ACTUAL_COST,
        timeframe=TimeframeType.CUSTOM,
        time_period=QueryTimePeriod(from_property=start, to=end),
        dataset=QueryDataset(
            granularity=GranularityType.NONE,
            aggregation={"totalCost": QueryAggregation(name="Cost", function="Sum")},
            grouping=[QueryGrouping(type="Dimension", name=group_by)],
        ),
    )


def parse_results(result: Any) -> dict[str, float]:
    """Turn a QueryResult into a {group_key: total_cost} mapping.

    The API returns rows as positional lists; the column order is described in
    ``result.columns`` so we locate the cost and grouping columns by name.
    """
    columns = [c.name for c in result.columns]
    try:
        cost_idx = columns.index("Cost")
    except ValueError:
        cost_idx = 0
    # The grouping dimension is the first non-cost, non-currency string column.
    group_idx = next(
        (i for i, c in enumerate(columns) if c not in ("Cost", "Currency")),
        1,
    )

    totals: dict[str, float] = {}
    for row in result.rows or []:
        key = str(row[group_idx]) if row[group_idx] is not None else "(untagged)"
        totals[key] = totals.get(key, 0.0) + float(row[cost_idx])
    return totals


def render_table(totals: dict[str, float], group_by: str) -> str:
    """Return a human-readable, descending-cost table as a string."""
    if not totals:
        return "No cost data returned for the requested range."
    rows = sorted(totals.items(), key=lambda kv: kv[1], reverse=True)
    grand_total = sum(v for _, v in rows)
    width = max(len(group_by), *(len(k) for k, _ in rows))
    lines = [
        f"{group_by.ljust(width)}  {'COST':>14}",
        f"{'-' * width}  {'-' * 14}",
    ]
    for key, value in rows:
        lines.append(f"{key.ljust(width)}  {value:>14.2f}")
    lines.append(f"{'-' * width}  {'-' * 14}")
    lines.append(f"{'TOTAL'.ljust(width)}  {grand_total:>14.2f}")
    return "\n".join(lines)


def write_csv(path: str, totals: dict[str, float], group_by: str) -> None:
    """Write the cost mapping to a CSV file at ``path``."""
    rows = sorted(totals.items(), key=lambda kv: kv[1], reverse=True)
    with open(path, "w", newline="", encoding="utf-8") as handle:
        writer = csv.writer(handle)
        writer.writerow([group_by, "cost"])
        for key, value in rows:
            writer.writerow([key, f"{value:.4f}"])


def main(argv: list[str] | None = None) -> int:
    """Entry point. Returns a process exit code."""
    args = parse_args(argv)

    try:
        start, end = resolve_date_range(args)
    except ValueError as exc:
        sys.stderr.write(f"ERROR: {exc}\n")
        return 2

    scope = f"/subscriptions/{args.subscription}"
    try:
        credential = DefaultAzureCredential()
        client = CostManagementClient(credential)
        query = build_query(start, end, args.group_by)
        result = client.query.usage(scope=scope, parameters=query)
        totals = parse_results(result)
    except ClientAuthenticationError as exc:
        sys.stderr.write(f"ERROR: Azure authentication failed: {exc}. Try 'az login'.\n")
        return 3
    except HttpResponseError as exc:
        sys.stderr.write(f"ERROR: Azure Cost Management API call failed: {exc}\n")
        return 4

    print(f"Azure cost report  {start.date()} -> {end.date()}  subscription={args.subscription}")
    print(render_table(totals, args.group_by))

    if args.output:
        try:
            write_csv(args.output, totals, args.group_by)
            print(f"\nCSV written to {args.output}")
        except OSError as exc:
            sys.stderr.write(f"ERROR: failed to write CSV: {exc}\n")
            return 5

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
