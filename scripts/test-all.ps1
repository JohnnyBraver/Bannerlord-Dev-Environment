param([switch]$NoRestore, [Alias('AutomationRepository')][string]$CombinedRepository, [string]$WorkspaceRoot,
    [ValidateSet('Auto','Combined','Split')][string]$Layout = 'Auto')
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Bannerlord.Workspace.ps1"
Invoke-BannerlordVerification -Test @PSBoundParameters
