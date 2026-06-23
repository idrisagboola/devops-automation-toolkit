#!/usr/bin/env bash
#
# log_rotate.sh - Rotate, compress, and prune log files in a directory.
#
# A dependency-free alternative to logrotate for ad-hoc hosts and containers.
# Compresses logs matching a glob, keeps the most recent N compressed copies,
# and truncates the live log in place so open file handles keep writing.
#
# Usage:
#   log_rotate.sh -d <log-dir> [-p '*.log'] [-k 7] [-m 10] [-n] [-h]
#
# Options:
#   -d, --dir DIR       Directory containing logs (required).
#   -p, --pattern GLOB  Filename glob to rotate (default: *.log).
#   -k, --keep N        Number of compressed generations to keep (default: 7).
#   -m, --min-size MB   Only rotate files at least this many MB (default: 1).
#   -n, --dry-run       Show actions without changing anything.
#   -h, --help          Show this help.
#
set -euo pipefail

usage() { sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; }
log()   { printf '[%s] %s\n' "$(date -u +%FT%TZ)" "$*" >&2; }
die()   { log "ERROR: $*"; exit 1; }

LOG_DIR=""
PATTERN="*.log"
KEEP=7
MIN_MB=1
DRY_RUN=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    -d|--dir)      LOG_DIR="${2:-}"; shift 2 ;;
    -p|--pattern)  PATTERN="${2:-}"; shift 2 ;;
    -k|--keep)     KEEP="${2:-}"; shift 2 ;;
    -m|--min-size) MIN_MB="${2:-}"; shift 2 ;;
    -n|--dry-run)  DRY_RUN=1; shift ;;
    -h|--help)     usage; exit 0 ;;
    *)             die "Unknown argument: $1 (try --help)" ;;
  esac
done

[[ -n "$LOG_DIR" ]] || die "missing --dir (try --help)"
[[ -d "$LOG_DIR" ]] || die "log directory not found: $LOG_DIR"
command -v gzip >/dev/null 2>&1 || die "gzip not found on PATH"

MIN_BYTES=$(( MIN_MB * 1024 * 1024 ))
TS="$(date -u +%Y%m%d-%H%M%S)"
rotated=0

shopt -s nullglob
for logfile in "$LOG_DIR"/$PATTERN; do
  [[ -f "$logfile" ]] || continue
  # Skip already-compressed files.
  case "$logfile" in *.gz) continue ;; esac

  size=$(wc -c < "$logfile")
  if (( size < MIN_BYTES )); then
    log "skip (size $((size/1024))KB < ${MIN_MB}MB): $logfile"
    continue
  fi

  archive="${logfile}.${TS}.gz"
  log "rotating: $logfile -> $archive"
  if [[ "$DRY_RUN" -eq 1 ]]; then
    log "[dry-run] gzip -c $logfile > $archive ; : > $logfile"
  else
    gzip -c "$logfile" > "$archive"
    : > "$logfile"   # truncate in place; preserves inode for open handles
  fi
  rotated=$((rotated + 1))

  # Prune old generations for this base name (portable; no mapfile).
  base="$(basename "$logfile")"
  gens=()
  while IFS= read -r gen; do
    [[ -n "$gen" ]] && gens+=("$gen")
  done < <(ls -1t "$LOG_DIR/$base".*.gz 2>/dev/null || true)
  if (( ${#gens[@]} > KEEP )); then
    for old in "${gens[@]:KEEP}"; do
      log "pruning old generation: $old"
      [[ "$DRY_RUN" -eq 1 ]] || rm -f "$old"
    done
  fi
done
shopt -u nullglob

log "Done. Rotated ${rotated} file(s)."
