[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Repository,
    [ValidateSet('Auto','Development','Release','Historical')][string]$DependencyMode = 'Auto',
    [string]$ReleaseRoot,
    [string[]]$Mods,
    [ValidateSet('Agnostic','Installed')][string]$GameVersionMode,
    [ValidateSet('Release','Debug')][string]$Configuration = 'Release',
    [switch]$NoRestore
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Bannerlord.Release.ps1"
. "$PSScriptRoot/Bannerlord.Build.ps1"
. "$PSScriptRoot/Bannerlord.Manifest.ps1"
if ($ReleaseRoot) { $ReleaseRoot = (Resolve-Path -LiteralPath $ReleaseRoot).Path }
Push-Location -LiteralPath $Repository
try {
    $selected = @(Select-BannerlordModules $Mods)
    $solution = !$Mods -and (Test-Path -LiteralPath 'BannerlordMods.sln')
    if ($solution) {
        Invoke-BannerlordDotNet build 'BannerlordMods.sln' $Configuration -NoRestore:$NoRestore -DependencyMode $DependencyMode -ReleaseRoot $ReleaseRoot
    }
    foreach ($module in $selected) {
        if (!$solution) {
            Invoke-BannerlordDotNet build $module.Project $Configuration -NoRestore:$NoRestore -DependencyMode $DependencyMode -ReleaseRoot $ReleaseRoot
        }
        $null = New-BannerlordManifest $module $Configuration $GameVersionMode
    }
} finally { Pop-Location }
