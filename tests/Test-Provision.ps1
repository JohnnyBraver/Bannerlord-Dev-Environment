#requires -Version 7.3
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$trial = Join-Path $root ".tmp/provision-$([guid]::NewGuid().ToString('N').Substring(0,10))"
$setup = "$trial/scripts/setup.ps1"
$seed = "$trial/source/Bannerlord-Sample"
$checkout = "$trial/Bannerlord-Sample"
$manifest = "$trial/workspace.json"
function Expect-Failure($Message) {
    try { & $setup -SourceRoot "$trial/source" } catch {
        if ("$_" -like "*$Message*") { return }
        throw
    }
    throw "Expected $Message"
}
try {
    $null = New-Item -ItemType Directory -Path "$trial/scripts","$trial/config",$seed,"$trial/game/bin/Win64_Shipping_Client"
    Copy-Item "$root/scripts/setup.ps1" $setup
    Copy-Item "$root/config/local.example.props" "$trial/config/"
    Set-Content "$trial/game/bin/Win64_Shipping_Client/TaleWorlds.Core.dll" 'path fixture'
    git -C $seed init -q -b main
    Set-Content "$seed/file" 'seed'
    git -C $seed add file
    git -C $seed -c user.email=test@example.invalid -c user.name=Test -c commit.gpgsign=false commit -qm Seed
    if ($LASTEXITCODE) { throw 'Could not create seed' }
    $entry = @{name='Bannerlord-Sample';remote='example/Bannerlord-Sample'}
    $spec = @{repositories=@($entry,@{name='Bannerlord-Future';remote='example/Future';mode='pending'})}
    $spec | ConvertTo-Json | Set-Content $manifest
    & $setup -GameRoot "$trial/game" -SourceRoot "$trial/source" -WhatIf
    if ((Test-Path $checkout) -or (Test-Path "$trial/config/local.props")) { throw 'Preview made changes' }
    & $setup -GameRoot "$trial/game" -SourceRoot "$trial/source"
    if ((Get-Content "$checkout/file") -ne 'seed' -or (Test-Path "$trial/Bannerlord-Future")) { throw 'Unexpected clone' }
    $hash = (Get-FileHash "$trial/config/local.props").Hash
    Set-Content "$checkout/file" 'local edit'
    & $setup -SourceRoot "$trial/source"
    if ((Get-Content "$checkout/file") -ne 'local edit' -or $hash -ne (Get-FileHash "$trial/config/local.props").Hash) {
        throw 'Existing checkout or local configuration replaced'
    }
    git -C $checkout remote set-url origin https://example.invalid/unrelated
    Expect-Failure 'Unexpected origin'
    $entry.name = 'Bannerlord-../escape'
    $spec | ConvertTo-Json | Set-Content $manifest
    Expect-Failure 'Invalid or duplicate'
    $entry.name = 'Bannerlord-Empty'
    $spec | ConvertTo-Json | Set-Content $manifest
    $null = New-Item -ItemType Directory "$trial/Bannerlord-Empty"
    Expect-Failure 'Occupied destination'
    Write-Host 'Workspace provisioning checks passed.'
} finally {
    if ((Split-Path $trial) -eq (Join-Path $root '.tmp') -and (Split-Path $trial -Leaf) -match '^provision-[a-f0-9]{10}$') {
        Remove-Item -LiteralPath $trial -Recurse -Force
    }
}
