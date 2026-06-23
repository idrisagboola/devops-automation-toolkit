#Requires -Modules ActiveDirectory
<#
.SYNOPSIS
    Audit Active Directory user accounts for stale, disabled, or risky state.

.DESCRIPTION
    Reports user accounts that are disabled, locked out, have passwords set to
    never expire, or have not logged on within a staleness window. Useful for
    periodic access reviews and joiner/mover/leaver hygiene. Read-only: it never
    modifies directory objects. Requires the RSAT ActiveDirectory module and
    rights to read user account control attributes.

.PARAMETER SearchBase
    Distinguished name to scope the search, e.g. 'OU=Staff,DC=corp,DC=local'.
    Defaults to the whole domain.

.PARAMETER StaleDays
    Flag accounts with no logon in this many days (default: 90).

.PARAMETER CsvPath
    Optional path to export the audit results as CSV.

.EXAMPLE
    ./Invoke-ADUserAudit.ps1 -StaleDays 60 | Format-Table -AutoSize

.EXAMPLE
    ./Invoke-ADUserAudit.ps1 -SearchBase 'OU=Staff,DC=corp,DC=local' -CsvPath ./reports/ad-audit.csv

.NOTES
    Author : Idris Agboola
    License: MIT
#>
[CmdletBinding()]
param(
    [Parameter()] [string] $SearchBase,
    [Parameter()] [int]    $StaleDays = 90,
    [Parameter()] [string] $CsvPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

try {
    if (-not (Get-Module -ListAvailable -Name ActiveDirectory)) {
        throw "ActiveDirectory module not found. Install RSAT AD PowerShell tools."
    }

    $cutoff = (Get-Date).AddDays(-$StaleDays)
    $props  = @('Enabled', 'LockedOut', 'LastLogonDate', 'PasswordNeverExpires',
                'PasswordLastSet', 'whenCreated')

    $getParams = @{ Filter = '*'; Properties = $props }
    if ($SearchBase) { $getParams['SearchBase'] = $SearchBase }

    Write-Verbose "Querying AD users..."
    $users = Get-ADUser @getParams

    $audit = foreach ($u in $users) {
        $isStale = (-not $u.LastLogonDate) -or ($u.LastLogonDate -lt $cutoff)
        $flags = [System.Collections.Generic.List[string]]::new()
        if (-not $u.Enabled)            { $flags.Add('Disabled') }
        if ($u.LockedOut)               { $flags.Add('LockedOut') }
        if ($u.PasswordNeverExpires)    { $flags.Add('PwdNeverExpires') }
        if ($u.Enabled -and $isStale)   { $flags.Add("Stale>${StaleDays}d") }

        [pscustomobject]@{
            SamAccountName       = $u.SamAccountName
            Name                 = $u.Name
            Enabled              = $u.Enabled
            LastLogonDate        = $u.LastLogonDate
            PasswordNeverExpires = $u.PasswordNeverExpires
            Flags                = ($flags -join ',')
        }
    }

    # Surface accounts needing attention first.
    $audit = $audit | Sort-Object -Property @{ Expression = { [string]::IsNullOrEmpty($_.Flags) } }, SamAccountName

    if ($CsvPath) {
        $dir = Split-Path -Parent $CsvPath
        if ($dir -and -not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $audit | Export-Csv -Path $CsvPath -NoTypeInformation -Encoding UTF8
        Write-Verbose "Wrote CSV: $CsvPath"
    }

    $flagged = ($audit | Where-Object { $_.Flags }).Count
    Write-Host "Audited $($audit.Count) account(s); $flagged flagged."
    $audit
}
catch {
    Write-Error "Invoke-ADUserAudit failed: $($_.Exception.Message)"
    exit 1
}
