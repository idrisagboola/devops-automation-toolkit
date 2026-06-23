# Usage Reference

A per-script reference for every tool in the toolkit. All scripts support
`-h` / `--help` (Python and Bash) or `Get-Help <script>.ps1 -Full` (PowerShell).

> Authentication is never hard-coded. AWS uses the standard credential chain
> (profiles, env vars, IAM roles). Azure uses `az login` / Managed Identity /
> a service principal via `DefaultAzureCredential`. Kubernetes uses your
> current `kubeconfig` context.

---

## Python (`python/`)

| Script | Purpose | Cloud / API | Key arguments | Example |
| --- | --- | --- | --- | --- |
| `aws_cost_report.py` | Cost report grouped by a dimension | AWS Cost Explorer (`ce:GetCostAndUsage`) | `--days`, `--start/--end`, `--group-by`, `--granularity`, `--metric`, `--output`, `--profile`, `--region` | `python python/aws_cost_report.py --days 30 --group-by SERVICE --output costs.csv` |
| `azure_cost_report.py` | Cost report for a subscription | Azure Cost Management Query API | `--subscription/-s`, `--days`, `--start/--end`, `--group-by`, `--output` | `python python/azure_cost_report.py -s <sub-id> --days 30 --group-by ServiceName` |
| `aks_pod_health.py` | Summarise pod phases / restarts / not-ready pods | Kubernetes API (kubeconfig) | `--namespace/-n`, `--all-namespaces/-A`, `--context`, `--restart-threshold`, `--fail-over` | `python python/aks_pod_health.py -A --restart-threshold 5` |
| `s3_lifecycle_audit.py` | Flag buckets missing lifecycle/versioning/encryption/public-access controls | AWS S3 / S3control | `--prefix`, `--require-versioning`, `--fail-on-violations`, `--profile` | `python python/s3_lifecycle_audit.py --require-versioning --fail-on-violations` |
| `find_untagged_resources.py` | List resources missing required tags | AWS Resource Groups Tagging API | `--required` (space-separated keys), `--region`, `--resource-type` (repeatable), `--output`, `--profile` | `python python/find_untagged_resources.py --required Owner CostCenter Environment` |

### Quick start

```bash
python3 -m venv .venv && source .venv/bin/activate
pip install -r python/requirements.txt
python python/aws_cost_report.py --help
```

---

## Bash (`bash/`)

| Script | Purpose | Requires | Key arguments | Example |
| --- | --- | --- | --- | --- |
| `backup_to_blob.sh` | Tar a directory and upload to Azure Blob Storage | `az`, `tar` | `-s <src>`, `-a <account>`, `-c <container>`, `-p/--prefix`, `-r/--retention`, `-n/--dry-run` | `bash bash/backup_to_blob.sh -s /var/data -a mystorageacct -c backups` |
| `log_rotate.sh` | Rotate / compress / prune log files by age or size | coreutils, `gzip` | `-d <dir>`, `-p <glob>`, `-k <keep-days>`, `-m <max-MB>`, `-n` | `bash bash/log_rotate.sh -d /var/log/app -k 7 -m 50` |
| `k8s_cleanup.sh` | Delete Evicted/Failed/Succeeded pods | `kubectl` | `-N <ns>` / `-A`, `--phases`, `--evicted-only`, `--dry-run` | `bash bash/k8s_cleanup.sh -A --evicted-only --dry-run` |
| `tls_expiry_check.sh` | Warn on TLS certs nearing expiry | `openssl` | `-w <days>`, `host[:port] ...` | `bash bash/tls_expiry_check.sh -w 30 example.com:443 api.internal:8443` |
| `ebs_snapshot.sh` | Snapshot tagged EBS volumes and prune old snapshots | `aws` CLI | `-k/--tag-key`, `-v/--tag-value`, `-r/--region`, `-R/--retention`, `--dry-run` | `bash bash/ebs_snapshot.sh --tag-key Backup --tag-value daily --retention 14` |

All Bash scripts run under `set -euo pipefail`, parse arguments, validate
required inputs, and support `--dry-run` where they mutate state.

---

## PowerShell (`powershell/`)

| Script | Purpose | Requires | Key parameters | Example |
| --- | --- | --- | --- | --- |
| `Get-AzVMInventory.ps1` | Inventory VMs (size, OS, power state, tags) | `Az` module | `-SubscriptionId`, `-ResourceGroupName`, `-CsvPath` | `./powershell/Get-AzVMInventory.ps1 -CsvPath vms.csv` |
| `Set-AzResourceTags.ps1` | Tag matched resources (merge by default) | `Az` module | `-Tags`, `-ResourceGroupName`, `-ResourceType`, `-Replace`, `-WhatIf` | `./powershell/Set-AzResourceTags.ps1 -Tags @{Owner='platform'} -WhatIf` |
| `Invoke-ADUserAudit.ps1` | Audit AD users for stale/disabled/risky state | `ActiveDirectory` module | `-StaleDays`, `-SearchBase`, `-CsvPath` | `./powershell/Invoke-ADUserAudit.ps1 -StaleDays 90 -CsvPath audit.csv` |

Each script ships comment-based help. View it with:

```powershell
Get-Help ./powershell/Get-AzVMInventory.ps1 -Full
```

---

## Exit codes (Python & Bash)

| Code | Meaning |
| --- | --- |
| `0` | Success |
| `1` | Generic runtime / API error |
| `2` | Missing dependency or bad usage |
| `3` | Authentication / credentials error |

CI (`.github/workflows/lint.yml`) lints all three languages on every push and
pull request. Run the same checks locally with `make lint`.
