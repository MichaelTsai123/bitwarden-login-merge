<#
.SYNOPSIS
  Scan for equivalent Bitwarden logins and optionally merge their URI lists.
.DESCRIPTION
  The default scan never edits or trashes items. Apply requires three typed
  confirmations. Use an unlocked official Bitwarden CLI for your own vault.
.PARAMETER Apply
  Enable the interactive merge and trash phases after the read-only scan.
.PARAMETER Demo
  Scan bundled synthetic records without starting the Bitwarden CLI.
.PARAMETER Help
  Show this help and exit without starting the Bitwarden CLI.
.EXAMPLE
  .\Merge-BitwardenLogin.ps1 -Demo
.EXAMPLE
  .\Merge-BitwardenLogin.ps1
.EXAMPLE
  .\Merge-BitwardenLogin.ps1 -Apply
#>
[CmdletBinding()]
param(
    [switch]$Apply,
    [switch]$Demo,
    [switch]$Help
)

#requires -Version 5.1
$ErrorActionPreference = 'Stop'
if ($Help) {
    Get-Help $PSCommandPath -Full
    return
}
if ($Apply -and $Demo) {
    throw 'Demo is read-only. Run it without -Apply.'
}

Import-Module (Join-Path $PSScriptRoot 'BitwardenLoginMerge.psm1') -ErrorAction Stop
try {
    Invoke-BitwardenLoginMerge -Root $PSScriptRoot -Apply:$Apply -Demo:$Demo
} catch {
    if ($_.Exception.Message.StartsWith('Bitwarden Login Merge: ', [StringComparison]::Ordinal)) {
        throw $_.Exception.Message
    }
    throw 'Unexpected failure. If Apply was running, inspect your vault and Trash before retrying.'
}
