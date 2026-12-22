[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Repository,
    [ValidateSet('Auto','Development','Release','Historical')][string]$DependencyMode = 'Auto',
    [string]$ReleaseRoot,
    [Alias('Project')][string[]]$TestProject,
    [string]$Filter,
    [ValidateSet('Release','Debug')][string]$Configuration = 'Release',
    [switch]$NoRestore
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Bannerlord.Build.ps1"
if ($ReleaseRoot) { $ReleaseRoot = (Resolve-Path -LiteralPath $ReleaseRoot).Path }
Push-Location -LiteralPath $Repository
try {
    if (Test-Path -LiteralPath 'Test-Library.ps1') {
        if ($TestProject -or $Filter -or $Configuration -ne 'Release') { throw 'Library checks require an unfiltered Release build.' }
        & "$PSScriptRoot/build.ps1" -Repository . -NoRestore:$NoRestore
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File Test-Library.ps1
        if ($LASTEXITCODE) { throw 'Library checks failed.' }
        return
    }
    $projects = @(Get-ChildItem -LiteralPath tests -Recurse -File -Filter '*.Tests.csproj' | Sort-Object FullName)
    if ($TestProject) {
        $projects = @($projects | Where-Object {
            $name = $_.BaseName
            $TestProject | Where-Object { $name -like "*$_*" }
        })
    }
    if (!$projects.Count) { throw "No matching test projects in $PWD" }
    foreach ($project in $projects) {
        Invoke-BannerlordDotNet test $project.FullName $Configuration -NoRestore:$NoRestore -Filter $Filter -DependencyMode $DependencyMode -ReleaseRoot $ReleaseRoot
    }
} finally { Pop-Location }
