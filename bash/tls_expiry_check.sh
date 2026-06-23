#!/usr/bin/env bash
#
# tls_expiry_check.sh - Check TLS certificate expiry for one or more hosts.
#
# Connects to each host:port over TLS, reads the leaf certificate, and reports
# days remaining until expiry. Exits non-zero if any certificate expires within
# the warning threshold - handy as a Nagios/cron/CI check.
#
# Usage:
#   tls_expiry_check.sh -w 30 host1[:443] host2:8443 ...
#   tls_expiry_check.sh -w 14 -f hosts.txt
#
# Options:
#   -w, --warn DAYS   Warn/fail if expiry is within this many days (default: 30).
#   -f, --file FILE   Read hosts (one per line, '#' comments ok) from FILE.
#   -h, --help        Show this help.
#
set -euo pipefail

usage() { sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; }
log()   { printf '%s\n' "$*" >&2; }
die()   { log "ERROR: $*"; exit 2; }

WARN_DAYS=30
HOSTS=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    -w|--warn) WARN_DAYS="${2:-}"; shift 2 ;;
    -f|--file)
      [[ -f "${2:-}" ]] || die "host file not found: ${2:-}"
      while IFS= read -r line; do
        line="${line%%#*}"; line="$(echo "$line" | xargs || true)"
        [[ -n "$line" ]] && HOSTS+=("$line")
      done < "$2"
      shift 2 ;;
    -h|--help) usage; exit 0 ;;
    -*)        die "Unknown option: $1 (try --help)" ;;
    *)         HOSTS+=("$1"); shift ;;
  esac
done

[[ ${#HOSTS[@]} -gt 0 ]] || die "no hosts given (try --help)"
command -v openssl >/dev/null 2>&1 || die "openssl not found on PATH"

# Cross-platform 'date -> epoch' for an openssl notAfter string.
to_epoch() {
  local d="$1"
  if date -d "$d" +%s >/dev/null 2>&1; then
    date -d "$d" +%s              # GNU date
  else
    date -j -f "%b %e %T %Y %Z" "$d" +%s 2>/dev/null  # BSD/macOS date
  fi
}

now=$(date +%s)
exit_code=0

printf '%-35s %-12s %s\n' "HOST" "DAYS-LEFT" "STATUS"
printf '%s\n' "---------------------------------------------------------------"

for entry in "${HOSTS[@]}"; do
  host="${entry%%:*}"
  port="${entry##*:}"
  [[ "$port" == "$host" ]] && port=443

  not_after=$(echo | openssl s_client -servername "$host" -connect "${host}:${port}" 2>/dev/null \
                | openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2 || true)

  if [[ -z "$not_after" ]]; then
    printf '%-35s %-12s %s\n' "${host}:${port}" "-" "UNREACHABLE"
    exit_code=1
    continue
  fi

  exp_epoch=$(to_epoch "$not_after" || echo "")
  if [[ -z "$exp_epoch" ]]; then
    printf '%-35s %-12s %s\n' "${host}:${port}" "-" "PARSE-ERROR"
    exit_code=1
    continue
  fi

  days_left=$(( (exp_epoch - now) / 86400 ))
  status="OK"
  if (( days_left < 0 )); then
    status="EXPIRED"; exit_code=1
  elif (( days_left <= WARN_DAYS )); then
    status="WARN(<=${WARN_DAYS}d)"; exit_code=1
  fi
  printf '%-35s %-12s %s\n' "${host}:${port}" "$days_left" "$status"
done

exit "$exit_code"
