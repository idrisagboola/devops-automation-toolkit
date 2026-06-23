#!/usr/bin/env bash
#
# ebs_snapshot.sh - Snapshot tagged EBS volumes and prune old snapshots.
#
# Finds EBS volumes matching a tag filter, creates a point-in-time snapshot of
# each (tagged with a backup marker and source volume id), then deletes
# snapshots created by this tool older than a retention window.
#
# Usage:
#   ebs_snapshot.sh --tag-key Backup --tag-value daily [--region eu-west-1] [options]
#
# Options:
#   -k, --tag-key KEY       Tag key used to select volumes (default: Backup).
#   -v, --tag-value VAL     Tag value to match (default: daily).
#   -r, --region REGION     AWS region (default: $AWS_REGION or eu-west-1).
#   -R, --retention DAYS    Delete tool-made snapshots older than N days (default: 7).
#       --profile NAME      AWS named profile.
#       --dry-run           Show actions without calling create/delete.
#   -h, --help              Show this help.
#
# Requires: aws CLI v2; permissions ec2:DescribeVolumes, ec2:CreateSnapshot,
# ec2:CreateTags, ec2:DescribeSnapshots, ec2:DeleteSnapshot.
#
set -euo pipefail

usage() { sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; }
log()   { printf '[%s] %s\n' "$(date -u +%FT%TZ)" "$*" >&2; }
die()   { log "ERROR: $*"; exit 1; }

TAG_KEY="Backup"
TAG_VALUE="daily"
REGION="${AWS_REGION:-eu-west-1}"
RETENTION=7
PROFILE=""
DRY_RUN=0
TOOL_TAG="CreatedBy=ebs_snapshot.sh"

while [[ $# -gt 0 ]]; do
  case "$1" in
    -k|--tag-key)   TAG_KEY="${2:-}"; shift 2 ;;
    -v|--tag-value) TAG_VALUE="${2:-}"; shift 2 ;;
    -r|--region)    REGION="${2:-}"; shift 2 ;;
    -R|--retention) RETENTION="${2:-}"; shift 2 ;;
    --profile)      PROFILE="${2:-}"; shift 2 ;;
    --dry-run)      DRY_RUN=1; shift ;;
    -h|--help)      usage; exit 0 ;;
    *)              die "Unknown argument: $1 (try --help)" ;;
  esac
done

command -v aws >/dev/null 2>&1 || die "aws CLI not found on PATH"
AWS=(aws --region "$REGION")
[[ -n "$PROFILE" ]] && AWS+=(--profile "$PROFILE")

log "Selecting volumes where tag:${TAG_KEY}=${TAG_VALUE} in ${REGION}"
VOLUMES=()
while IFS= read -r vid; do
  [[ -n "$vid" ]] && VOLUMES+=("$vid")
done < <("${AWS[@]}" ec2 describe-volumes \
  --filters "Name=tag:${TAG_KEY},Values=${TAG_VALUE}" \
  --query 'Volumes[].VolumeId' --output text | tr '\t' '\n' | sed '/^$/d')

if [[ ${#VOLUMES[@]} -eq 0 ]]; then
  log "No matching volumes found. Nothing to snapshot."
else
  for vol in "${VOLUMES[@]}"; do
    desc="Automated backup of ${vol} on $(date -u +%FT%TZ)"
    log "Snapshotting ${vol}"
    if [[ "$DRY_RUN" -eq 1 ]]; then
      log "[dry-run] create-snapshot --volume-id ${vol}"
      continue
    fi
    snap_id=$("${AWS[@]}" ec2 create-snapshot \
      --volume-id "$vol" --description "$desc" \
      --tag-specifications \
        "ResourceType=snapshot,Tags=[{Key=CreatedBy,Value=ebs_snapshot.sh},{Key=SourceVolume,Value=${vol}}]" \
      --query 'SnapshotId' --output text)
    log "  created ${snap_id}"
  done
fi

# --- Prune old tool-made snapshots ---
if [[ "$RETENTION" -gt 0 ]]; then
  cutoff=$(( $(date +%s) - RETENTION * 86400 ))
  log "Pruning ${TOOL_TAG} snapshots older than ${RETENTION} day(s)"
  while read -r snap_id start_time; do
    [[ -z "$snap_id" ]] && continue
    # Normalize ISO8601 to epoch (GNU or BSD date).
    if snap_epoch=$(date -d "$start_time" +%s 2>/dev/null); then :; \
    elif snap_epoch=$(date -j -f "%Y-%m-%dT%H:%M:%S" "${start_time%%.*}" +%s 2>/dev/null); then :; \
    else snap_epoch=0; fi
    if (( snap_epoch != 0 && snap_epoch < cutoff )); then
      log "  deleting ${snap_id} (created ${start_time})"
      [[ "$DRY_RUN" -eq 1 ]] || "${AWS[@]}" ec2 delete-snapshot --snapshot-id "$snap_id"
    fi
  done < <("${AWS[@]}" ec2 describe-snapshots --owner-ids self \
            --filters "Name=tag:CreatedBy,Values=ebs_snapshot.sh" \
            --query 'Snapshots[].[SnapshotId,StartTime]' --output text)
fi

log "Done."
