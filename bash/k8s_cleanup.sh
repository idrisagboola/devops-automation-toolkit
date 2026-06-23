#!/usr/bin/env bash
#
# k8s_cleanup.sh - Delete Evicted / Failed / Succeeded pods from a cluster.
#
# Node-pressure evictions and completed Jobs leave behind terminal pods that
# clutter 'kubectl get pods' and consume etcd objects. This safely deletes pods
# in a terminal phase (Failed/Succeeded) and pods evicted by the kubelet.
#
# Usage:
#   k8s_cleanup.sh [-n <namespace>|-A] [--phases Failed,Succeeded] [-n] [-h]
#
# Options:
#   -N, --namespace NS   Target namespace (default: default).
#   -A, --all-namespaces Operate across all namespaces.
#   -p, --phases LIST    Comma-separated pod phases to delete (default: Failed,Succeeded).
#       --evicted-only   Only delete pods with reason=Evicted (implies phase Failed).
#       --dry-run        Show what would be deleted without deleting.
#   -h, --help           Show this help.
#
set -euo pipefail

usage() { sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; }
log()   { printf '[%s] %s\n' "$(date -u +%FT%TZ)" "$*" >&2; }
die()   { log "ERROR: $*"; exit 1; }

NAMESPACE="default"
ALL_NS=0
PHASES="Failed,Succeeded"
EVICTED_ONLY=0
DRY_RUN=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    -N|--namespace)     NAMESPACE="${2:-}"; shift 2 ;;
    -A|--all-namespaces) ALL_NS=1; shift ;;
    -p|--phases)        PHASES="${2:-}"; shift 2 ;;
    --evicted-only)     EVICTED_ONLY=1; shift ;;
    --dry-run)          DRY_RUN=1; shift ;;
    -h|--help)          usage; exit 0 ;;
    *)                  die "Unknown argument: $1 (try --help)" ;;
  esac
done

command -v kubectl >/dev/null 2>&1 || die "kubectl not found on PATH"

NS_ARGS=(-n "$NAMESPACE")
SCOPE="namespace=$NAMESPACE"
if [[ "$ALL_NS" -eq 1 ]]; then
  NS_ARGS=(--all-namespaces)
  SCOPE="all namespaces"
fi

deleted=0

delete_pod() {
  local ns="$1" name="$2" reason="$3"
  log "deleting pod ${ns}/${name} (${reason})"
  if [[ "$DRY_RUN" -eq 1 ]]; then
    return 0
  fi
  if kubectl delete pod "$name" -n "$ns" --ignore-not-found >/dev/null 2>&1; then
    deleted=$((deleted + 1))
  else
    log "WARN: failed to delete ${ns}/${name}"
  fi
}

if [[ "$EVICTED_ONLY" -eq 1 ]]; then
  log "Scanning for Evicted pods in ${SCOPE}"
  # status.reason=Evicted is set on the pod by the kubelet.
  while read -r ns name reason; do
    [[ -z "$name" ]] && continue
    [[ "$reason" == "Evicted" ]] && delete_pod "$ns" "$name" "Evicted"
  done < <(kubectl get pods "${NS_ARGS[@]}" \
            -o jsonpath='{range .items[*]}{.metadata.namespace}{" "}{.metadata.name}{" "}{.status.reason}{"\n"}{end}' \
            2>/dev/null)
else
  IFS=',' read -ra WANT <<< "$PHASES"
  log "Scanning for pods in phases [${PHASES}] in ${SCOPE}"
  while read -r ns name phase; do
    [[ -z "$name" ]] && continue
    for p in "${WANT[@]}"; do
      if [[ "$phase" == "$p" ]]; then
        delete_pod "$ns" "$name" "phase=$phase"
        break
      fi
    done
  done < <(kubectl get pods "${NS_ARGS[@]}" \
            -o jsonpath='{range .items[*]}{.metadata.namespace}{" "}{.metadata.name}{" "}{.status.phase}{"\n"}{end}' \
            2>/dev/null)
fi

log "Done. Deleted ${deleted} pod(s)$([[ $DRY_RUN -eq 1 ]] && echo ' (dry-run: 0 actually removed)')."
