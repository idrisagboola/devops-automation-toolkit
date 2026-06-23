#!/usr/bin/env python3
"""Generate an AWS cost report using the Cost Explorer API.

This CLI queries AWS Cost Explorer for unblended costs over a date range,
grouped by a chosen dimension (SERVICE by default), and prints a sorted
table plus an optional CSV export.

Requires:
    - boto3 (see requirements.txt)
    - AWS credentials resolvable by the default boto3 chain
      (env vars, shared config/credentials file, or an instance/role profile)
    - The IAM principal must allow ``ce:GetCostAndUsage``

Examples:
    # Last 30 days grouped by service
    python aws_cost_report.py --days 30

    # Explicit range, grouped by linked account, exported to CSV
    python aws_cost_report.py --start 2026-05-01 --end 2026-06-01 \
        --group-by LINKED_ACCOUNT --output costs.csv
"""

from __future__ import annotations

import argparse
import csv
import datetime as dt
import sys
from typing import Any

try:
    import boto3
    from botocore.exceptions import BotoCoreError, ClientError, NoCredentialsError
except ImportError:  # pragma: no cover - import guard for friendlier errors
    sys.stderr.write("ERROR: boto3 is not installed. Run 'pip install -r requirements.txt'.\n")
    sys.exit(2)


VALID_GROUP_DIMENSIONS = {
    "SERVICE",
    "LINKED_ACCOUNT",
    "REGION",
    "INSTANCE_TYPE",
    "USAGE_TYPE",
    "RECORD_TYPE",
}


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    """Build and parse command-line arguments."""
    parser = argparse.ArgumentParser(
        description="Generate an AWS Cost Explorer cost report.",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    range_group = parser.add_argument_group("date range")
    range_group.add_argument(
        "--days",
        type=int,
        default=30,
        help="Look back this many days from today (ignored if --start/--end given).",
    )
    range_group.add_argument("--start", help="Start date (inclusive), YYYY-MM-DD.")
    range_group.add_argument("--end", help="End date (exclusive), YYYY-MM-DD.")
    parser.add_argument(
        "--group-by",
        default="SERVICE",
        choices=sorted(VALID_GROUP_DIMENSIONS),
        help="Cost Explorer dimension to group costs by.",
    )
    parser.add_argument(
        "--granularity",
        default="MONTHLY",
        choices=["DAILY", "MONTHLY"],
        help="Reporting granularity.",
    )
    parser.add_argument(
        "--metric",
        default="UnblendedCost",
        choices=["UnblendedCost", "BlendedCost", "AmortizedCost", "NetUnblendedCost"],
        help="Cost metric to retrieve.",
    )
    parser.add_argument(
        "--profile",
        help="Named AWS profile (overrides default credential resolution).",
    )
    parser.add_argument(
        "--region",
        default="us-east-1",
        help="Region for the Cost Explorer endpoint (CE is fronted in us-east-1).",
    )
    parser.add_argument("--output", help="Optional path to write the report as CSV.")
    return parser.parse_args(argv)


def resolve_date_range(args: argparse.Namespace) -> tuple[str, str]:
    """Return (start, end) ISO date strings from CLI args."""
    if args.start and args.end:
        start, end = args.start, args.end
    elif args.start or args.end:
        raise ValueError("--start and --end must be supplied together.")
    else:
        today = dt.date.today()
        start = (today - dt.timedelta(days=args.days)).isoformat()
        end = today.isoformat()

    for label, value in (("start", start), ("end", end)):
        try:
            dt.date.fromisoformat(value)
        except ValueError as exc:
            raise ValueError(f"Invalid {label} date '{value}': {exc}") from exc

    if dt.date.fromisoformat(start) >= dt.date.fromisoformat(end):
        raise ValueError("start date must be strictly before end date.")
    return start, end


def fetch_costs(
    client: Any,
    start: str,
    end: str,
    granularity: str,
    metric: str,
    group_by: str,
) -> dict[str, float]:
    """Aggregate costs per group key across all returned pages."""
    totals: dict[str, float] = {}
    next_token: str | None = None

    while True:
        kwargs: dict[str, Any] = {
            "TimePeriod": {"Start": start, "End": end},
            "Granularity": granularity,
            "Metrics": [metric],
            "GroupBy": [{"Type": "DIMENSION", "Key": group_by}],
        }
        if next_token:
            kwargs["NextPageToken"] = next_token

        response = client.get_cost_and_usage(**kwargs)

        for period in response.get("ResultsByTime", []):
            for group in period.get("Groups", []):
                key = group["Keys"][0] if group.get("Keys") else "(unknown)"
                amount = float(group["Metrics"][metric]["Amount"])
                totals[key] = totals.get(key, 0.0) + amount

        next_token = response.get("NextPageToken")
        if not next_token:
            break

    return totals


def render_table(totals: dict[str, float], group_by: str) -> str:
    """Return a human-readable, descending-cost table as a string."""
    if not totals:
        return "No cost data returned for the requested range."

    rows = sorted(totals.items(), key=lambda kv: kv[1], reverse=True)
    grand_total = sum(v for _, v in rows)
    width = max(len(group_by), *(len(k) for k, _ in rows))

    lines = [
        f"{group_by.ljust(width)}  {'COST (USD)':>14}",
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
        writer.writerow([group_by, "cost_usd"])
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

    try:
        session = boto3.Session(profile_name=args.profile) if args.profile else boto3.Session()
        client = session.client("ce", region_name=args.region)
        totals = fetch_costs(client, start, end, args.granularity, args.metric, args.group_by)
    except NoCredentialsError:
        sys.stderr.write(
            "ERROR: No AWS credentials found. Configure the AWS CLI or set "
            "AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY.\n"
        )
        return 3
    except (ClientError, BotoCoreError) as exc:
        sys.stderr.write(f"ERROR: AWS API call failed: {exc}\n")
        return 4

    print(f"AWS cost report  {start} -> {end}  ({args.metric}, {args.granularity})")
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
