#requires -Version 7.0
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Repository, [string]$BaseRef = 'origin/main')
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Bannerlord.Release.ps1"
Push-Location -LiteralPath $Repository
try {
    if (Invoke-ReleaseGit @('rev-parse','--show-prefix')) { throw 'Specify the repository root.' }
    $head = Invoke-ReleaseGit @('rev-parse','HEAD')
    $plan = @(Get-ReleasePlan $BaseRef $head)
    Write-Host "Validated $($plan.Count) changed module(s) at $head."
    $plan | Select-Object Id, VersionText, Tag
} finally { Pop-Location }
