#requires -Version 7.3
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
$tool = Join-Path $root 'tools/BannerlordInspector'
$exe = Join-Path $tool 'bin/Release/net472/BannerlordInspector.exe'
$oldBin = $env:BANNERLORD_GAME_BIN
$fixture = Join-Path ([IO.Path]::GetTempPath()) ("Inspector-{0}.dll" -f [guid]::NewGuid())
function Test-Query([int]$Expected, [string[]]$Options) {
    $PSNativeCommandUseErrorActionPreference = $false
    $result = & $exe --assembly $fixture --type 'Sample+Inner' @Options 2>&1
    if ($LASTEXITCODE -ne $Expected) { throw "Unexpected result for $Options $result" }
    $result | ForEach-Object { "$_" }
}
try {
    dotnet build $tool -c Release -p:UseSharedCompilation=false --nologo -v:q
    if ($LASTEXITCODE) { throw 'Inspector build failed' }
    $env:BANNERLORD_GAME_BIN = Split-Path $fixture
    Add-Type -OutputAssembly $fixture -TypeDefinition @"
public class Sample {
    public abstract class Inner {
        public abstract void Missing();
        public string Pick(int value) => value > 0 ? "Marker A" : "Marker B";
        public string Pick(string value) => value;
    }
}
"@
    $all = @(Test-Query 0 @('--member','Pick','--il'))
    if (@($all -match '^METHOD ').Count -ne 2) { throw 'Overloads missing' }
    $one = @('--member','Pick(System.Int32)')
    $full = @(Test-Query 0 ($one + '--il'))
    if (@($full -match '^METHOD ').Count -ne 1 -or !($full -match 'br\S*\s+IL_')) {
        throw 'Expected one overload with a labeled branch'
    }
    $hits = @(Test-Query 0 ($one + @('--contains','mArKeR','--context','0')))
    if (@($hits -match '^> IL_').Count -ne 2 -or ($hits -match '^  IL_')) { throw 'Context zero' }
    $wide = @(Test-Query 0 ($one + @('--contains','marker','--context','100')))
    if (($wide -replace '^>', ' ' -join "`n") -cne ($full -join "`n")) { throw 'Overlapping windows' }
    if (!(Test-Query 0 @('--member','Missing','--il') | Select-String '<no body>')) { throw 'Missing body' }
    $null = Test-Query 1 ($one + @('--contains','absent'))
    $null = Test-Query 1 @('--member','Unknown','--il')
    $null = Test-Query 2 ($one + @('--context','2'))
    $null = Test-Query 2 ($one + @('--contains','A','--context','-1'))
    $null = Test-Query 2 @('--il','--list')
    Write-Host 'Inspector fixture checks passed.'
} finally {
    $env:BANNERLORD_GAME_BIN = $oldBin
    if (Test-Path -LiteralPath $fixture) { Remove-Item -LiteralPath $fixture }
}
