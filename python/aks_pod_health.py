#!/usr/bin/env python3
"""Report on pod health across an AKS (or any Kubernetes) cluster.

Connects to a Kubernetes cluster using the local kubeconfig (or in-cluster
config) and summarises pod health: counts by phase, container restart hot
spots, and a list of pods that are not Running/Succeeded. Exits non-zero when
unhealthy pods exceed a configurable threshold, making it CI/cron friendly.

Requires:
    - kubernetes (see requirements.txt)
    - A reachable cluster context. For AKS:
        az aks get-credentials --resource-group <rg> --name <cluster>

Examples:
    python aks_pod_health.py
    python aks_pod_health.py --namespace production --restart-threshold 5
    python aks_pod_health.py --all-namespaces --fail-over 0
"""

from __future__ import annotations

import argparse
import sys
from collections import Counter
from typing import Any

try:
    from kubernetes import client, config
    from kubernetes.client.rest import ApiException
    from kubernetes.config.config_exception import ConfigException
except ImportError:  # pragma: no cover
    sys.stderr.write("ERROR: kubernetes client not installed. Run 'pip install -r requirements.txt'.\n")
    sys.exit(2)


HEALTHY_PHASES = {"Running", "Succeeded"}


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    """Build and parse command-line arguments."""
    parser = argparse.ArgumentParser(
        description="Summarise Kubernetes/AKS pod health.",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    scope = parser.add_mutually_exclusive_group()
    scope.add_argument("-n", "--namespace", default="default", help="Namespace to inspect.")
    scope.add_argument(
        "-A",
        "--all-namespaces",
        action="store_true",
        help="Inspect pods across all namespaces.",
    )
    parser.add_argument(
        "--context",
        help="kubeconfig context to use (defaults to current context).",
    )
    parser.add_argument(
        "--restart-threshold",
        type=int,
        default=10,
        help="Flag containers whose restart count is at or above this value.",
    )
    parser.add_argument(
        "--fail-over",
        type=int,
        default=-1,
        help="Exit non-zero if unhealthy pod count exceeds this number (-1 disables the gate).",
    )
    return parser.parse_args(argv)


def load_kube(context: str | None) -> None:
    """Load kube config from the environment, falling back to in-cluster."""
    try:
        config.load_kube_config(context=context)
    except ConfigException:
        # Running inside a pod with a mounted service account.
        config.load_incluster_config()


def container_restarts(pod: Any) -> int:
    """Return the total restart count across all containers in a pod."""
    statuses = pod.status.container_statuses or []
    return sum(cs.restart_count for cs in statuses)


def list_pods(api: Any, namespace: str | None, all_ns: bool) -> list[Any]:
    """Fetch the pod list for the requested scope."""
    if all_ns:
        return api.list_pod_for_all_namespaces().items
    return api.list_namespaced_pod(namespace=namespace).items


def analyse(pods: list[Any], restart_threshold: int) -> dict[str, Any]:
    """Compute phase counts, unhealthy pods, and restart hot spots."""
    phase_counts: Counter[str] = Counter()
    unhealthy: list[tuple[str, str, str]] = []
    hot_restarts: list[tuple[str, str, int]] = []

    for pod in pods:
        ns = pod.metadata.namespace
        name = pod.metadata.name
        phase = pod.status.phase or "Unknown"
        phase_counts[phase] += 1

        if phase not in HEALTHY_PHASES:
            reason = pod.status.reason or phase
            unhealthy.append((ns, name, reason))

        restarts = container_restarts(pod)
        if restarts >= restart_threshold:
            hot_restarts.append((ns, name, restarts))

    hot_restarts.sort(key=lambda t: t[2], reverse=True)
    return {
        "phase_counts": phase_counts,
        "unhealthy": unhealthy,
        "hot_restarts": hot_restarts,
        "total": len(pods),
    }


def render(report: dict[str, Any], restart_threshold: int) -> str:
    """Render the analysis as a human-readable report string."""
    lines: list[str] = []
    lines.append(f"Pods inspected: {report['total']}")
    lines.append("")
    lines.append("Phase breakdown:")
    for phase, count in sorted(report["phase_counts"].items()):
        lines.append(f"  {phase:<12} {count}")

    lines.append("")
    if report["unhealthy"]:
        lines.append(f"Unhealthy pods ({len(report['unhealthy'])}):")
        for ns, name, reason in report["unhealthy"]:
            lines.append(f"  [{ns}] {name}  ->  {reason}")
    else:
        lines.append("Unhealthy pods: none")

    lines.append("")
    if report["hot_restarts"]:
        lines.append(f"Pods at/above restart threshold ({restart_threshold}):")
        for ns, name, restarts in report["hot_restarts"]:
            lines.append(f"  [{ns}] {name}  restarts={restarts}")
    else:
        lines.append(f"Pods at/above restart threshold ({restart_threshold}): none")
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    """Entry point. Returns a process exit code."""
    args = parse_args(argv)

    try:
        load_kube(args.context)
    except ConfigException as exc:
        sys.stderr.write(
            f"ERROR: could not load Kubernetes config: {exc}. Run 'az aks get-credentials ...' first.\n"
        )
        return 3

    api = client.CoreV1Api()
    try:
        pods = list_pods(api, args.namespace, args.all_namespaces)
    except ApiException as exc:
        sys.stderr.write(f"ERROR: Kubernetes API call failed: {exc.reason}\n")
        return 4

    report = analyse(pods, args.restart_threshold)
    scope = "all namespaces" if args.all_namespaces else f"namespace '{args.namespace}'"
    print(f"AKS pod health report ({scope})")
    print(render(report, args.restart_threshold))

    unhealthy_count = len(report["unhealthy"])
    if args.fail_over >= 0 and unhealthy_count > args.fail_over:
        sys.stderr.write(
            f"\nFAIL: {unhealthy_count} unhealthy pod(s) exceeds threshold of {args.fail_over}.\n"
        )
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
