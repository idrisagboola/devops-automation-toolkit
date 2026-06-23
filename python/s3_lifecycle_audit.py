#!/usr/bin/env python3
"""Audit S3 buckets for lifecycle, versioning, and public-access posture.

Walks every bucket reachable by the caller (or a filtered subset) and reports
whether each has a lifecycle configuration, versioning, default encryption, and
public-access block. Buckets missing recommended controls are flagged. Exits
non-zero when any bucket fails policy, so it can gate a pipeline.

Requires:
    - boto3 (see requirements.txt)
    - IAM permissions: s3:ListAllMyBuckets, s3:GetLifecycleConfiguration,
      s3:GetBucketVersioning, s3:GetEncryptionConfiguration,
      s3:GetBucketPublicAccessBlock, s3:GetBucketLocation

Examples:
    python s3_lifecycle_audit.py
    python s3_lifecycle_audit.py --prefix logs- --require-versioning
    python s3_lifecycle_audit.py --fail-on-violations
"""

from __future__ import annotations

import argparse
import sys
from dataclasses import dataclass, field
from typing import Any

try:
    import boto3
    from botocore.exceptions import BotoCoreError, ClientError, NoCredentialsError
except ImportError:  # pragma: no cover
    sys.stderr.write("ERROR: boto3 is not installed. Run 'pip install -r requirements.txt'.\n")
    sys.exit(2)


@dataclass
class BucketAudit:
    """Holds the audited posture of a single S3 bucket."""

    name: str
    region: str = "unknown"
    has_lifecycle: bool = False
    versioning: str = "Disabled"
    encrypted: bool = False
    public_block: bool = False
    violations: list[str] = field(default_factory=list)


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    """Build and parse command-line arguments."""
    parser = argparse.ArgumentParser(
        description="Audit S3 buckets for lifecycle and security controls.",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    parser.add_argument("--profile", help="Named AWS profile to use.")
    parser.add_argument("--prefix", help="Only audit buckets whose name starts with this.")
    parser.add_argument(
        "--require-versioning",
        action="store_true",
        help="Treat missing versioning as a violation.",
    )
    parser.add_argument(
        "--fail-on-violations",
        action="store_true",
        help="Exit non-zero if any bucket has a violation.",
    )
    return parser.parse_args(argv)


def _safe(call: Any, ignore_codes: tuple[str, ...]) -> Any | None:
    """Run an S3 getter, returning None for expected "not configured" errors."""
    try:
        return call()
    except ClientError as exc:
        code = exc.response.get("Error", {}).get("Code", "")
        if code in ignore_codes:
            return None
        raise


def audit_bucket(s3: Any, name: str, require_versioning: bool) -> BucketAudit:
    """Inspect a single bucket and return its audit record."""
    audit = BucketAudit(name=name)

    loc = _safe(lambda: s3.get_bucket_location(Bucket=name), ())
    if loc is not None:
        audit.region = loc.get("LocationConstraint") or "us-east-1"

    lifecycle = _safe(
        lambda: s3.get_bucket_lifecycle_configuration(Bucket=name),
        ("NoSuchLifecycleConfiguration",),
    )
    audit.has_lifecycle = bool(lifecycle and lifecycle.get("Rules"))

    versioning = _safe(lambda: s3.get_bucket_versioning(Bucket=name), ())
    audit.versioning = (versioning or {}).get("Status", "Disabled")

    enc = _safe(
        lambda: s3.get_bucket_encryption(Bucket=name),
        ("ServerSideEncryptionConfigurationNotFoundError",),
    )
    audit.encrypted = bool(enc)

    pab = _safe(
        lambda: s3.get_public_access_block(Bucket=name),
        ("NoSuchPublicAccessBlockConfiguration",),
    )
    cfg = (pab or {}).get("PublicAccessBlockConfiguration", {})
    audit.public_block = all(
        cfg.get(k, False)
        for k in (
            "BlockPublicAcls",
            "IgnorePublicAcls",
            "BlockPublicPolicy",
            "RestrictPublicBuckets",
        )
    )

    if not audit.has_lifecycle:
        audit.violations.append("no lifecycle rules")
    if not audit.encrypted:
        audit.violations.append("no default encryption")
    if not audit.public_block:
        audit.violations.append("public access not fully blocked")
    if require_versioning and audit.versioning != "Enabled":
        audit.violations.append("versioning not enabled")
    return audit


def render(audits: list[BucketAudit]) -> str:
    """Render the audit list as a readable report string."""
    if not audits:
        return "No buckets matched the filter."
    lines: list[str] = []
    for a in audits:
        status = "OK" if not a.violations else "FAIL"
        lines.append(
            f"[{status}] {a.name} ({a.region})  "
            f"lifecycle={a.has_lifecycle} versioning={a.versioning} "
            f"encrypted={a.encrypted} public_blocked={a.public_block}"
        )
        for v in a.violations:
            lines.append(f"        - {v}")
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    """Entry point. Returns a process exit code."""
    args = parse_args(argv)

    try:
        session = boto3.Session(profile_name=args.profile) if args.profile else boto3.Session()
        s3 = session.client("s3")
        buckets = s3.list_buckets().get("Buckets", [])
    except NoCredentialsError:
        sys.stderr.write("ERROR: No AWS credentials found.\n")
        return 3
    except (ClientError, BotoCoreError) as exc:
        sys.stderr.write(f"ERROR: failed to list buckets: {exc}\n")
        return 4

    names = [b["Name"] for b in buckets]
    if args.prefix:
        names = [n for n in names if n.startswith(args.prefix)]

    audits: list[BucketAudit] = []
    for name in sorted(names):
        try:
            audits.append(audit_bucket(s3, name, args.require_versioning))
        except (ClientError, BotoCoreError) as exc:
            sys.stderr.write(f"WARN: skipping bucket {name}: {exc}\n")

    print("S3 lifecycle and security audit")
    print(render(audits))

    violations = sum(1 for a in audits if a.violations)
    print(f"\n{violations} of {len(audits)} bucket(s) have violations.")

    if args.fail_on_violations and violations:
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
