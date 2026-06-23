#Requires -Modules Az.Accounts, Az.Resources
<#
.SYNOPSIS
    Apply or merge tags onto Azure resources matched by name, type, or group.

.DESCRIPTION
    Bulk-tags resources for governance and cost allocation. By default tags are
    MERGED with any existing tags; use -Replace to overwrite the full tag set.
    Supports -WhatIf / -Confirm so changes can be previewed safely before they
    are applied. Requires an authenticated context (Connect-AzAccount).

.PARAMETER Tags
    Hashtable of tags to apply, e.g. @{ Owner = 'platform'; Env = 'prod' }.

.PARAMETER ResourceGroupName
    Restrict to a single resource group.

.PARAMETER ResourceType
    Restrict to a resource type, e.g. 'Microsoft.Compute/virtualMachines'.

.PARAMETER Replace
    Replace the entire tag set instead of merging.

.EXAMPLE
    ./Set-AzResourceTags.ps1 -Tags @{ Owner='platform'; CostCenter='1234' } -ResourceGroupName prod-rg -WhatIf

.EXAMPLE
    ./Set-AzResourceTags.ps1 -Tags @{ Env='prod' } -ResourceType 'Microsoft.Storage/storageAccounts'

.NOTES
    Author : Idris Agboola
    License: MIT
#>
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    [Parameter(Mandatory = $true)] [hashtable] $Tags,
    [Parameter()] [string] $ResourceGroupName,
    [Parameter()] [string] $ResourceType,
    [Parameter()] [switch] $Replace
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

try {
    if (-not (Get-AzContext -ErrorAction SilentlyContinue)) {
        throw "No Azure context. Run 'Connect-AzAccount' first."
    }
    if ($Tags.Count -eq 0) { throw "Provide at least one tag via -Tags." }

    $query = @{}
    if ($ResourceGroupName) { $query['ResourceGroupName'] = $ResourceGroupName }
    if ($ResourceType)      { $query['ResourceType']      = $ResourceType }

    $resources = Get-AzResource @query
    Write-Verbose "Matched $($resources.Count) resource(s)."

    $updated = 0
    foreach ($res in $resources) {
        $newTags = @{}
        if (-not $Replace -and $res.Tags) {
            foreach ($k in $res.Tags.Keys) { $newTags[$k] = $res.Tags[$k] }
        }
        foreach ($k in $Tags.Keys) { $newTags[$k] = $Tags[$k] }

        if ($PSCmdlet.ShouldProcess($res.Name, "Set tags ($($Tags.Keys -join ', '))")) {
            Update-AzTag -ResourceId $res.ResourceId -Tag $newTags -Operation Replace | Out-Null
            $updated++
        }
    }

    Write-Host "Tagged $updated resource(s)."
}
catch {
    Write-Error "Set-AzResourceTags failed: $($_.Exception.Message)"
    exit 1
}
