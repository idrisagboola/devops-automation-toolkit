#!/usr/bin/env bash
#
# backup_to_blob.sh - Archive a directory and upload it to Azure Blob Storage.
#
# Creates a timestamped tar.gz of a source directory and uploads it to a blob
# container using the Azure CLI. Optionally prunes local archives older than a
# retention window. Intended for cron-driven backups of config / data dirs.
#
# Usage:
#   backup_to_blob.sh -s <src-dir> -a <storage-account> -c <container> [options]
#
# Options:
#   -s, --source DIR        Directory to back up (required).
#   -a, --account NAME      Azure Storage account name (or $AZURE_STORAGE_ACCOUNT).
#   -c, --container NAME    Blob container name (or $AZURE_STORAGE_CONTAINER).
#   -p, --prefix NAME       Archive name prefix (default: basename of source).
#   -w, --workdir DIR       Where to build the archive (default: /tmp).
#   -r, --retention DAYS    Delete local archives older than N days (default: 7).
#   -n, --dry-run           Print what would happen without uploading.
#   -h, --help              Show this help.
#
# Auth: relies on 'az login' / Managed Identity, or AZURE_STORAGE_KEY in env.
#
set -euo pipefail

usage() { sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'; }
log()   { printf '[%s] %s\n' "$(date -u +%FT%TZ)" "$*" >&2; }
die()   { log "ERROR: $*"; exit 1; }

SOURCE=""
ACCOUNT="${AZURE_STORAGE_ACCOUNT:-}"
CONTAINER="${AZURE_STORAGE_CONTAINER:-}"
PREFIX=""
WORKDIR="/tmp"
RETENTION=7
DRY_RUN=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    -s|--source)    SOURCE="${2:-}"; shift 2 ;;
    -a|--account)   ACCOUNT="${2:-}"; shift 2 ;;
    -c|--container) CONTAINER="${2:-}"; shift 2 ;;
    -p|--prefix)    PREFIX="${2:-}"; shift 2 ;;
    -w|--workdir)   WORKDIR="${2:-}"; shift 2 ;;
    -r|--retention) RETENTION="${2:-}"; shift 2 ;;
    -n|--dry-run)   DRY_RUN=1; shift ;;
    -h|--help)      usage; exit 0 ;;
    *)              die "Unknown argument: $1 (try --help)" ;;
  esac
done

[[ -n "$SOURCE" ]]    || die "missing --source (try --help)"
[[ -d "$SOURCE" ]]    || die "source directory not found: $SOURCE"
[[ -n "$ACCOUNT" ]]   || die "missing --account / \$AZURE_STORAGE_ACCOUNT"
[[ -n "$CONTAINER" ]] || die "missing --container / \$AZURE_STORAGE_CONTAINER"
command -v az  >/dev/null 2>&1 || die "az CLI not found on PATH"
command -v tar >/dev/null 2>&1 || die "tar not found on PATH"

[[ -n "$PREFIX" ]] || PREFIX="$(basename "$SOURCE")"
TS="$(date -u +%Y%m%d-%H%M%S)"
ARCHIVE="${WORKDIR%/}/${PREFIX}-${TS}.tar.gz"

log "Creating archive: $ARCHIVE"
if [[ "$DRY_RUN" -eq 1 ]]; then
  log "[dry-run] tar -czf $ARCHIVE -C $(dirname "$SOURCE") $(basename "$SOURCE")"
else
  tar -czf "$ARCHIVE" -C "$(dirname "$SOURCE")" "$(basename "$SOURCE")"
fi

BLOB_NAME="${PREFIX}/${PREFIX}-${TS}.tar.gz"
log "Uploading to az://${ACCOUNT}/${CONTAINER}/${BLOB_NAME}"
if [[ "$DRY_RUN" -eq 1 ]]; then
  log "[dry-run] az storage blob upload --account-name $ACCOUNT --container-name $CONTAINER --name $BLOB_NAME --file $ARCHIVE"
else
  AUTH_ARGS=(--account-name "$ACCOUNT")
  if [[ -n "${AZURE_STORAGE_KEY:-}" ]]; then
    AUTH_ARGS+=(--account-key "$AZURE_STORAGE_KEY")
  else
    AUTH_ARGS+=(--auth-mode login)
  fi
  az storage blob upload "${AUTH_ARGS[@]}" \
    --container-name "$CONTAINER" --name "$BLOB_NAME" \
    --file "$ARCHIVE" --overwrite >/dev/null
  log "Upload complete."
fi

if [[ "$RETENTION" -gt 0 ]]; then
  log "Pruning local archives older than ${RETENTION} day(s) in ${WORKDIR}"
  if [[ "$DRY_RUN" -eq 1 ]]; then
    find "$WORKDIR" -maxdepth 1 -name "${PREFIX}-*.tar.gz" -mtime "+${RETENTION}" -print
  else
    find "$WORKDIR" -maxdepth 1 -name "${PREFIX}-*.tar.gz" -mtime "+${RETENTION}" -delete
  fi
fi

log "Done."
