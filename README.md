# devops-automation-toolkit

[![CI - lint](https://img.shields.io/badge/CI-shellcheck%20%7C%20ruff%20%7C%20PSScriptAnalyzer-2088FF?logo=githubactions&logoColor=white)](.github/workflows/lint.yml)
[![Python](https://img.shields.io/badge/python-3.10%2B-3776AB?logo=python&logoColor=white)](python/)
[![Bash](https://img.shields.io/badge/bash-set%20--euo%20pipefail-4EAA25?logo=gnubash&logoColor=white)](bash/)
[![PowerShell](https://img.shields.io/badge/powershell-7%2B-5391FE?logo=powershell&logoColor=white)](powershell/)
[![Clouds](https://img.shields.io/badge/clouds-AWS%20%7C%20Azure%20%7C%20Kubernetes-FF9900?logo=amazonwebservices&logoColor=white)](#features)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

> Cross-cloud operations scripts in Python, Bash, and PowerShell for cost reporting, resource hygiene, and routine platform maintenance — credential-safe and CI-linted.

## Overview

This toolkit is a curated set of small, single-purpose automation scripts that a
platform / DevOps engineer reaches for on a normal week: pulling a cost report,
finding untagged or unencrypted resources, cleaning up dead Kubernetes pods,
rotating logs, snapshotting volumes, and inventorying VMs.

Every script is a real CLI with help text, argument validation, and explicit
error handling. Nothing reads secrets from the repository: AWS uses the standard
boto3 credential chain, Azure uses `DefaultAzureCredential` / `az login` /
Managed Identity, and Kubernetes uses your current kubeconfig context. The three
languages are intentional — they map to the environments these tasks actually
run in (Linux hosts, CI runners, and Windows / Active Directory estates).

## Architecture

```mermaid
flowchart TD
    subgraph OPERATOR["Operator / CI runner"]
        CLI["CLI entrypoints<br/>(--help, args, exit codes)"]
    end

    subgraph PY["python/"]
        AWSC["aws_cost_report.py"]
        AZC["azure_cost_report.py"]
        AKS["aks_pod_health.py"]
        S3A["s3_lifecycle_audit.py"]
        TAGS["find_untagged_resources.py"]
    end

    subgraph SH["bash/"]
        BAK["backup_to_blob.sh"]
        LOG["log_rotate.sh"]
        K8S["k8s_cleanup.sh"]
        TLS["tls_expiry_check.sh"]
        EBS["ebs_snapshot.sh"]
    end

    subgraph PS["powershell/"]
        VMI["Get-AzVMInventory.ps1"]
        SET["Set-AzResourceTags.ps1"]
        ADU["Invoke-ADUserAudit.ps1"]
    end

    CLI --> PY
    CLI --> SH
    CLI --> PS

    AWSC & S3A & TAGS & EBS --> AWS["AWS APIs<br/>Cost Explorer / S3 / EC2 / Tagging"]
    AZC & BAK & VMI & SET --> AZURE["Azure APIs<br/>Cost Mgmt / Blob / Compute / Resources"]
    AKS & K8S --> KUBE["Kubernetes API<br/>(kubeconfig context)"]
    ADU --> AD["Active Directory"]
    TLS --> NET["Remote TLS endpoints"]

    CI["GitHub Actions<br/>lint.yml"] -. "shellcheck / ruff / PSScriptAnalyzer" .-> PY & SH & PS
```

## Features

- **Cost reporting** — AWS Cost Explorer and Azure Cost Management reports grouped
  by service/account/region, with sorted tables and CSV export.
- **Resource hygiene** — find untagged resources, audit S3 buckets for
  lifecycle / versioning / encryption / public-access controls.
- **Kubernetes maintenance** — summarise pod health (phases, restarts, not-ready)
  and clean up Evicted/Failed/Succeeded pods, with `--dry-run`.
- **Host operations** — back up directories to Azure Blob, rotate/prune logs,
  snapshot tagged EBS volumes with retention, and check TLS cert expiry.
- **Windows / Azure estate** — VM inventory, bulk resource tagging (merge +
  `-WhatIf`), and an Active Directory stale-user audit.
- **Safe by default** — no embedded secrets, standard credential chains,
  `--dry-run`/`-WhatIf` on every mutating action, and consistent exit codes.
- **CI-linted** — shellcheck, ruff, and PSScriptAnalyzer run on every push/PR.

## Repository Structure

```text
devops-automation-toolkit/
├── README.md
├── LICENSE                      # MIT
├── Makefile                     # lint / format / syntax / clean targets
├── pyproject.toml               # ruff config
├── .gitignore
├── .env.example                 # placeholder env vars (never commit real values)
├── .github/
│   └── workflows/
│       └── lint.yml             # shellcheck + ruff + PSScriptAnalyzer
├── docs/
│   └── usage.md                 # per-script usage tables & exit codes
├── python/
│   ├── requirements.txt
│   ├── aws_cost_report.py
│   ├── azure_cost_report.py
│   ├── aks_pod_health.py
│   ├── s3_lifecycle_audit.py
│   └── find_untagged_resources.py
├── bash/
│   ├── backup_to_blob.sh
│   ├── log_rotate.sh
│   ├── k8s_cleanup.sh
│   ├── tls_expiry_check.sh
│   └── ebs_snapshot.sh
└── powershell/
    ├── Get-AzVMInventory.ps1
    ├── Set-AzResourceTags.ps1
    └── Invoke-ADUserAudit.ps1
```

## Prerequisites

| Stack | Needs | Auth |
| --- | --- | --- |
| Python | Python 3.10+, `pip install -r python/requirements.txt` | boto3 default chain / `DefaultAzureCredential` / kubeconfig |
| Bash | Bash 4+, plus the tool each script wraps (`az`, `aws`, `kubectl`, `openssl`, `tar`, `gzip`) | environment-provided CLI auth |
| PowerShell | PowerShell 7+, `Az` and/or `ActiveDirectory` modules | `Connect-AzAccount` / domain context |
| Linting (optional) | `ruff`, `shellcheck`, `PSScriptAnalyzer` | — |

## Quickstart / Usage

```bash
# 1. Clone
git clone https://github.com/idrisagboola/devops-automation-toolkit.git
cd devops-automation-toolkit

# 2. Python tools
python3 -m venv .venv && source .venv/bin/activate
pip install -r python/requirements.txt

# AWS cost report for the last 30 days, grouped by service
python python/aws_cost_report.py --days 30 --group-by SERVICE

# Audit S3 buckets, treat missing versioning as a violation, fail CI on findings
python python/s3_lifecycle_audit.py --require-versioning --fail-on-violations

# Find resources missing required tags (space-separated keys)
python python/find_untagged_resources.py --required Owner CostCenter Environment

# Summarise pod health across all namespaces
python python/aks_pod_health.py -A --restart-threshold 5
```

```bash
# 3. Bash tools (always preview mutations with --dry-run first)
bash bash/k8s_cleanup.sh -A --evicted-only --dry-run
bash bash/tls_expiry_check.sh -w 30 example.com:443 api.internal:8443
bash bash/ebs_snapshot.sh --tag-key Backup --tag-value daily --retention 14 --dry-run
```

```powershell
# 4. PowerShell tools
Connect-AzAccount
./powershell/Get-AzVMInventory.ps1 -CsvPath vms.csv
./powershell/Set-AzResourceTags.ps1 -Tags @{ Owner = 'platform' } -WhatIf
Get-Help ./powershell/Invoke-ADUserAudit.ps1 -Full
```

```bash
# 5. Lint everything locally (mirrors CI)
make lint
```

See [`docs/usage.md`](docs/usage.md) for full per-script argument tables and exit codes.

## Design Decisions / Why

- **Three languages on purpose.** Python for API-heavy reporting (rich SDKs),
  Bash for host-level glue that runs everywhere a shell does, and PowerShell for
  Azure/AD estates where it is the native automation language. Recruiters can see
  breadth without contrived examples.
- **No secrets, ever.** Auth comes from the ambient credential chain
  (profiles, env vars, instance roles, Managed Identity, kubeconfig). The repo
  ships only `.env.example` placeholders, and `.gitignore` blocks real secret files.
- **Mutations are opt-in.** Anything that deletes, snapshots, or tags supports
  `--dry-run` / `-WhatIf`, so the default behaviour is safe to run blind.
- **Consistent UX.** Every script has `--help`/comment-based help, argument
  validation, and documented exit codes (`0` ok, `2` usage/dependency,
  `3` auth) so they compose cleanly in pipelines.
- **CI-linted in three languages.** `make lint` and the GitHub Actions workflow
  run ruff, shellcheck, and PSScriptAnalyzer, keeping the examples honest.

## Cleanup

These scripts mostly read state. Where they create artifacts:

```bash
# Remove local caches and generated reports/CSVs
make clean

# Tear down the Python virtualenv
deactivate 2>/dev/null || true
rm -rf .venv

# Cloud artifacts created by mutating scripts are pruned by their own
# retention flags (ebs_snapshot.sh -R, backup_to_blob.sh -r, log_rotate.sh -k).
# To remove everything they produced immediately, re-run with a retention of 0,
# or delete by the tags/prefixes the scripts apply, e.g.:
#   aws ec2 describe-snapshots --filters Name=tag:CreatedBy,Values=ebs_snapshot.sh
```

No long-lived infrastructure is provisioned by this toolkit, so there is nothing
to `destroy`; cleanup is limited to local files and any snapshots/backups you
intentionally created.

## License

Released under the [MIT License](LICENSE). Copyright (c) 2026 Idris Agboola.
