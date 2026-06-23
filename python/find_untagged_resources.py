#!/usr/bin/env python3
"""Find AWS resources missing one or more required cost-allocation tags.

Uses the Resource Groups Tagging API to enumerate resources and reports any
that are missing required tag keys (e.g. Owner, Environment, CostCenter). This
is the backbone of tag-governance and cost-allocation hygiene. Exits non-zero
when untagged resources are found so it can fail a compliance pipeline.

Requires:
    - boto3 (see requirements.txt)
    - IAM permission: tag:GetResources

Examples:
    python find_untagged_resources.py --required Owner Environment CostCenter
    python find_untagged_resources.py --required Owner --region eu-west-1 --output gaps.csv
"""

from __future__ import annotations

import argparse
import csv
import sys
from typing import Any

try:
    import boto3
    from botocore.exceptions import BotoCoreError, ClientError, NoCredentialsError
except ImportError:  # pragma: no cover
    sys.stderr.write("ERROR: boto3 is not installed. Run 'pip install -r requirements.txt'.\n")
    sys.exit(2)


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    """Build and parse command-line arguments."""
    parser = argparse.ArgumentParser(
        description="Find AWS resources missing required tags.",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    parser.add_argument(
        "--required",
        nargs="+",
        default=["Owner", "Environment"],
        help="Tag keys that every resource must carry.",
    )
    parser.add_argument("--profile", help="Named AWS profile to use.")
    parser.add_argument("--region", help="AWS region (defaults to the session region).")
    parser.add_argument(
        "--resource-type",
        action="append",
        default=[],
        help="Restrict to a resource type filter, e.g. 'ec2:instance'. Repeatable.",
    )
    parser.add_argument("--output", help="Optional path to write missing-tag findings as CSV.")
    return parser.parse_args(argv)


def iter_resources(client: Any, resource_types: list[str]):
    """Yield every resource tag mapping, transparently paginating."""
    paginator = client.get_paginator("get_resources")
    page_kwargs: dict[str, Any] = {}
    if resource_types:
        page_kwargs["ResourceTypeFilters"] = resource_types
    for page in paginator.paginate(**page_kwargs):
        yield from page.get("ResourceTagMappingList", [])


def find_gaps(resources: Any, required: list[str]) -> list[tuple[str, list[str]]]:
    """Return (arn, missing_keys) for each resource missing required tags."""
    required_set = set(required)
    gaps: list[tuple[str, list[str]]] = []
    for res in resources:
        arn = res.get("ResourceARN", "(unknown)")
        present = {t["Key"] for t in res.get("Tags", [])}
        missing = sorted(required_set - present)
        if missing:
            gaps.append((arn, missing))
    return gaps


def render(gaps: list[tuple[str, list[str]]]) -> str:
    """Render the gap list as a readable report string."""
    if not gaps:
        return "All scanned resources carry the required tags."
    lines = [f"{len(gaps)} resource(s) missing required tags:"]
    for arn, missing in gaps:
        lines.append(f"  {arn}")
        lines.append(f"      missing: {', '.join(missing)}")
    return "\n".join(lines)


def write_csv(path: str, gaps: list[tuple[str, list[str]]]) -> None:
    """Write findings to a CSV with one row per (resource, missing-keys)."""
    with open(path, "w", newline="", encoding="utf-8") as handle:
        writer = csv.writer(handle)
        writer.writerow(["resource_arn", "missing_tags"])
        for arn, missing in gaps:
            writer.writerow([arn, ";".join(missing)])


def main(argv: list[str] | None = None) -> int:
    """Entry point. Returns a process exit code."""
    args = parse_args(argv)

    try:
        session = boto3.Session(profile_name=args.profile) if args.profile else boto3.Session()
        client = session.client("resourcegroupstaggingapi", region_name=args.region)
        resources = list(iter_resources(client, args.resource_type))
    except NoCredentialsError:
        sys.stderr.write("ERROR: No AWS credentials found.\n")
        return 3
    except (ClientError, BotoCoreError) as exc:
        sys.stderr.write(f"ERROR: tagging API call failed: {exc}\n")
        return 4

    gaps = find_gaps(resources, args.required)
    print(
        f"Tag governance audit  (required: {', '.join(args.required)})  scanned {len(resources)} resource(s)"
    )
    print(render(gaps))

    if args.output:
        try:
            write_csv(args.output, gaps)
            print(f"\nCSV written to {args.output}")
        except OSError as exc:
            sys.stderr.write(f"ERROR: failed to write CSV: {exc}\n")
            return 5

    return 1 if gaps else 0


if __name__ == "__main__":
    raise SystemExit(main())
