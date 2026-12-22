#requires -Version 7.3
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$Repository,
    [string[]]$Mods,
    [ValidateSet('Agnostic','Installed')][string]$GameVersionMode,
    [string]$ModulesRoot,
    [ValidateSet('Release','Debug')][string]$Configuration = 'Release',
    [switch]$NoRestore
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Bannerlord.Workspace.ps1"
. "$PSScriptRoot/Bannerlord.Build.ps1"
. "$PSScriptRoot/Bannerlord.Release.ps1"

# Deployment destination is independent of the installation used to compile.
if (!$ModulesRoot) { $ModulesRoot = (Get-BannerlordPaths).BannerlordModulesRoot }
if (!$ModulesRoot) { throw 'Configure a Modules directory or supply -ModulesRoot.' }
$destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ModulesRoot)
if ($destination -eq [IO.Path]::GetPathRoot($destination)) { throw 'Choose a Modules directory, not a drive root.' }
if ((Get-Item -Force -LiteralPath $destination -ErrorAction SilentlyContinue).Attributes -band [IO.FileAttributes]::ReparsePoint) {
    throw "Refusing to install through a link at $destination"
}

function Assert-InstallPath([string]$RelativePath) {
    $current = $destination
    foreach ($part in $RelativePath.Split('/')) {
        if (!$part -or $part -in '.','..' -or $part -match '[:\\]') { throw "Unsafe install path $RelativePath" }
        $current = Join-Path $current $part
        $item = Get-Item -Force -LiteralPath $current -ErrorAction SilentlyContinue
        if ($item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Refusing to install through a link at $current"
        }
    }
}

Push-Location -LiteralPath $Repository
try {
    $root = $PWD.Path
    if (Get-ReplayLocks) {
        throw 'Historical projects are for local verification and packaging only. Deployment could mix dependency revisions.'
    }
    $selected = @(Select-BannerlordModules $Mods)
    $siblings = Split-Path -Parent $root
    $combined = Test-Path -LiteralPath 'BannerlordMods.sln'
    $override = if ($combined) { $root }
    $catalog = @(Get-BannerlordCatalog $siblings $override $root)
    $plan = @(Get-BannerlordInstallPlan $catalog $root $selected.Id)
    $ids = @($plan.Id)
    $legacy = if (Test-Path -LiteralPath "$PSScriptRoot/historical-dependencies.json") {
        (Get-Content -Raw "$PSScriptRoot/historical-dependencies.json" | ConvertFrom-Json).LegacyDeployment
    }
    foreach ($override in $legacy.BinaryOverrides.PSObject.Properties) {
        if ($override.Name -in $ids -and [Environment]::GetEnvironmentVariable($override.Value)) {
            throw "Clear $($override.Value) to deploy from the same source used for compilation."
        }
    }
} finally { Pop-Location }

$mode = if ($GameVersionMode) { $GameVersionMode } else { 'project defaults' }
if (!$PSCmdlet.ShouldProcess($destination, "Build and deploy $($ids -join ', ') ($Configuration, $mode)")) { return }
$stage = [IO.Directory]::CreateTempSubdirectory('bannerlord-deploy-').FullName
try {
    $options = @{ OutputDirectory=$stage; Configuration=$Configuration; NoRestore=$NoRestore }
    if ($GameVersionMode) { $options.GameVersionMode = $GameVersionMode }
    foreach ($item in $plan) {
        & "$PSScriptRoot/package.ps1" -Repository $item.Repository -Mods $item.Id @options
    }
    # Build and validate every package before touching any installed module.
    $payload = Join-Path $stage 'payload'
    $files = foreach ($id in $ids) {
        $zip = Join-Path $stage "$id.zip"
        [IO.Compression.ZipFile]::ExtractToDirectory($zip, $payload)
        foreach ($file in Get-ChildItem -LiteralPath (Join-Path $payload $id) -Recurse -File) {
            $relative = [IO.Path]::GetRelativePath($payload, $file.FullName).Replace('\','/')
            Assert-InstallPath $relative
            $relative
        }
    }
    # Old combined installs may contain dependency DLLs that shadow other modules.
    $stale = if ($combined) {
        foreach ($id in $selected.Id) {
            foreach ($name in $legacy.StaleLibraries) {
                if ($name -notmatch '^[a-zA-Z0-9_.-]+$') { throw 'Invalid legacy assembly name.' }
                if ($name -eq $id) { continue }
                $relative = "$id/bin/Win64_Shipping_Client/$name.dll"
                Assert-InstallPath $relative
                $path = Join-Path $destination $relative
                if (Test-Path -LiteralPath $path -PathType Leaf) { $path }
            }
        }
    }
    foreach ($relative in $files) {
        $target = Join-Path $destination $relative
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $target))
        [IO.File]::Copy((Join-Path $payload $relative), $target, $true)
    }
    foreach ($path in $stale) { Remove-Item -LiteralPath $path -Force }
    Write-Host "Deployed $($ids -join ', ') to $destination"
} finally {
    if ((Split-Path -Parent $stage) -eq [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -and
        (Split-Path -Leaf $stage) -like 'bannerlord-deploy-*') {
        Remove-Item -LiteralPath $stage -Recurse -Force
    }
}
