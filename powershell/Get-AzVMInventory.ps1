#Requires -Modules Az.Accounts, Az.Compute
<#
.SYNOPSIS
    Produce an inventory of Azure virtual machines across a subscription.

.DESCRIPTION
    Enumerates VMs (optionally scoped to a resource group), resolving size,
    location, OS type, power state, and tags into a flat object stream. The
    result can be formatted as a table, exported to CSV, or piped into other
    cmdlets. Requires an authenticated context (Connect-AzAccount).

.PARAMETER SubscriptionId
    Target subscription. Defaults to the current Az context's subscription.

.PARAMETER ResourceGroupName
    Optional resource group to restrict the inventory to.

.PARAMETER CsvPath
    Optional path. When supplied, the inventory is also written to CSV.

.EXAMPLE
    ./Get-AzVMInventory.ps1 | Format-Table -AutoSize

.EXAMPLE
    ./Get-AzVMInventory.ps1 -ResourceGroupName prod-rg -CsvPath ./reports/vms.csv

.NOTES
    Author : Idris Agboola
    License: MIT
#>
[CmdletBinding()]
param(
    [Parameter()] [string] $SubscriptionId,
    [Parameter()] [string] $ResourceGroupName,
    [Parameter()] [string] $CsvPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Assert-AzContext {
    $ctx = Get-AzContext -ErrorAction SilentlyContinue
    if (-not $ctx) {
        throw "No Azure context. Run 'Connect-AzAccount' first."
    }
    return $ctx
}

try {
    Assert-AzContext | Out-Null

    if ($SubscriptionId) {
        Write-Verbose "Selecting subscription $SubscriptionId"
        Set-AzContext -SubscriptionId $SubscriptionId | Out-Null
    }

    $vmParams = @{ Status = $true }
    if ($ResourceGroupName) { $vmParams['ResourceGroupName'] = $ResourceGroupName }

    Write-Verbose "Querying virtual machines..."
    $vms = Get-AzVM @vmParams

    $inventory = foreach ($vm in $vms) {
        # PowerState comes through as e.g. 'PowerState/running'.
        $power = ($vm.Statuses |
            Where-Object { $_.Code -like 'PowerState/*' } |
            Select-Object -First 1).Code -replace 'PowerState/', ''

        $tagString = if ($vm.Tags) {
            ($vm.Tags.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ';'
        } else { '' }

        [pscustomobject]@{
            Name          = $vm.Name
            ResourceGroup = $vm.ResourceGroupName
            Location      = $vm.Location
            Size          = $vm.HardwareProfile.VmSize
            OsType        = $vm.StorageProfile.OsDisk.OsType
            PowerState    = if ($power) { $power } else { 'unknown' }
            Tags          = $tagString
        }
    }

    if ($CsvPath) {
        $dir = Split-Path -Parent $CsvPath
        if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $inventory | Export-Csv -Path $CsvPath -NoTypeInformation -Encoding UTF8
        Write-Verbose "Wrote CSV: $CsvPath"
    }

    $inventory
}
catch {
    Write-Error "Get-AzVMInventory failed: $($_.Exception.Message)"
    exit 1
}
