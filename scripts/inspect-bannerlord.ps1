param(
    [string]$Type = "",

    [string]$Member = "",
    [string]$Assembly = "",
    [string]$ListTypes = "",
    [switch]$List
)

$ErrorActionPreference = "Stop"

. "$PSScriptRoot\Bannerlord.Workspace.ps1"
$toolRoot = Join-Path $PSScriptRoot '..\tools\BannerlordInspector'
$toolExe = Join-Path $toolRoot 'bin\Release\net472\BannerlordInspector.exe'
if ([string]::IsNullOrWhiteSpace($Type) -and [string]::IsNullOrWhiteSpace($ListTypes)) {
    Write-Error "Pass either -Type <Full.Type.Name> or -ListTypes <filter>."
    exit 2
}

$options = @()
if (-not [string]::IsNullOrWhiteSpace($ListTypes)) {
    $options += @("--list-types", $ListTypes)
} else {
    $options += @("--type", $Type)
}
if (-not [string]::IsNullOrWhiteSpace($Member)) {
    $options += @("--member", $Member)
}
if (-not [string]::IsNullOrWhiteSpace($Assembly)) {
    $options += @("--assembly", $Assembly)
}
if ($List) {
    $options += "--list"
}

$previous = $env:BANNERLORD_GAME_BIN
try {
    if (!$previous) { $env:BANNERLORD_GAME_BIN = (Get-BannerlordPaths).BannerlordGameBin }
    if (!$env:BANNERLORD_GAME_BIN) { throw 'Configure the game with scripts/setup.ps1 first.' }
    dotnet build $toolRoot -c Release -p:UseSharedCompilation=false --nologo -v:q | Out-Host
    if ($LASTEXITCODE) { throw 'Inspector build failed.' }
    & $toolExe @options
    exit $LASTEXITCODE
} finally {
    $env:BANNERLORD_GAME_BIN = $previous
}
