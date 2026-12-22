#requires -Version 7.3
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$GameRoot,
    [string]$Manifest = "$PSScriptRoot/../workspace.json",
    [string]$SourceRoot,
    [switch]$SkipRepositories
)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$target = Join-Path $root 'config/local.props'
if ($GameRoot) {
    $game = (Resolve-Path -LiteralPath $GameRoot).ProviderPath
    if (!(Test-Path -LiteralPath "$game/bin/Win64_Shipping_Client/TaleWorlds.Core.dll" -PathType Leaf)) {
        throw "No Bannerlord client assemblies under $game"
    }
}
if (Test-Path -LiteralPath $target) {
    if ($GameRoot) {
        . "$PSScriptRoot/Bannerlord.Workspace.ps1"
        $current = (Get-BannerlordPaths).BannerlordGameRoot
        if (!$current -or (Resolve-Path -LiteralPath $current).Path -ne $game) {
            throw "Different game configuration. Review $target before continuing."
        }
    }
    Write-Host 'Keeping existing local.props.'
} elseif (!$GameRoot -and !$env:BannerlordGameRoot) {
    Write-Warning 'Game path is unset. Rerun with -GameRoot before building.'
}

if ($SourceRoot) { $SourceRoot = (Resolve-Path -LiteralPath $SourceRoot).Path }
$plan = @()
if (!$SkipRepositories) {
    if (!(Test-Path -LiteralPath $Manifest -PathType Leaf)) {
        if ($PSBoundParameters.ContainsKey('Manifest')) { throw "Missing manifest $Manifest" }
        $Manifest = "$root/workspace.example.json"
    }
    $spec = Get-Content -Raw -LiteralPath $Manifest | ConvertFrom-Json
    if ($spec.repositories -isnot [array]) { throw 'Expected a repositories array.' }
    $seen = @{}
    foreach ($repo in $spec.repositories) {
        $name = $repo.name
        $slug = $repo.remote
        if ($name -isnot [string] -or $name -cnotmatch '^Bannerlord-[A-Za-z0-9][A-Za-z0-9_-]*\z' -or
            $seen.ContainsKey($name) -or $slug -isnot [string] -or
            $slug -cnotmatch '^[A-Za-z0-9-]+/[A-Za-z0-9_-][A-Za-z0-9_.-]*\z') {
            throw "Invalid or duplicate workspace repository '$name'."
        }
        $seen[$name] = $true
        $mode = $repo.mode ?? 'remote'
        if ($mode -notin 'remote','local','pending') { throw "Invalid mode for $name" }
        $path = Join-Path $root $name
        $url = "https://github.com/$slug.git"
        $source = if ($SourceRoot) { Join-Path $SourceRoot $name } else { $url }
        if ($mode -eq 'pending') {
            Write-Host "Pending cutover, skipped $name"
            continue
        }
        if (Test-Path -LiteralPath $path) {
            $item = Get-Item -Force -LiteralPath $path
            if (!$item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
                !(Test-Path -LiteralPath "$path/.git")) { throw "Occupied destination $path" }
            $top = git -C $path rev-parse --show-toplevel
            if ($LASTEXITCODE -or (Resolve-Path -LiteralPath $top).Path -ne $path) { throw "Invalid checkout $name" }
            $origin = git -C $path remote get-url origin
            if ($LASTEXITCODE -or $origin -notin $source,$url,"https://github.com/$slug","git@github.com:$slug.git","git@github.com:$slug",($source.Replace('\','/'))) {
                throw "Unexpected origin for $name. Existing checkout left untouched."
            }
            if ($mode -eq 'remote' -or $SourceRoot) {
                git -C $path rev-parse --verify --quiet HEAD | Out-Null
                if ($LASTEXITCODE) { throw "Empty checkout $name" }
            }
            Write-Host "Keeping $name"
            continue
        }
        if ($mode -eq 'local' -and !$SourceRoot) {
            Write-Warning "Restore $name from your private backup or supply -SourceRoot."
            continue
        }
        $plan += [pscustomobject]@{Name=$name; Path=$path; Source=$source}
    }
    if ($spec.combinedRepository -and !$seen.ContainsKey($spec.combinedRepository)) { throw 'Unknown combinedRepository.' }
}

foreach ($entry in $plan) {
    if (!$PSCmdlet.ShouldProcess($entry.Path, "Clone $($entry.Source)")) { continue }
    git ls-remote --exit-code -- $entry.Source HEAD | Out-Null
    if ($LASTEXITCODE) { throw "Missing, inaccessible or empty origin for $($entry.Name)" }
    git clone --quiet --no-hardlinks -- $entry.Source $entry.Path
    if ($LASTEXITCODE) { throw "Clone failed for $($entry.Name)" }
}
if ($GameRoot -and !(Test-Path -LiteralPath $target) -and $PSCmdlet.ShouldProcess($target,'Write game configuration')) {
    [xml]$xml = Get-Content -LiteralPath "$root/config/local.example.props" -Raw
    $xml.SelectSingleNode('/Project/PropertyGroup/BannerlordGameRoot').InnerText = $game
    $xml.Save($target)
    Write-Host "Configured $target"
}
