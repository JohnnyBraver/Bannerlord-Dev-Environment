. "$PSScriptRoot/Bannerlord.Dependencies.ps1"

function Restore-HistoricalProject($Lock, $Folder, $Repository, $Project, [string[]]$Files) {
    $revision = (Get-Content -Raw -LiteralPath $Lock).Trim()
    if ($revision -cnotmatch '^[a-f0-9]{40}$') { throw "Invalid $Lock revision" }
    $cache = Join-Path $PWD ".tmp/$Folder/$revision"
    if (Test-Path -LiteralPath "$cache/$Project/$Project.csproj") { return }
    $sibling = Join-Path (Split-Path $PWD.Path -Parent) $Repository
    if (!(Test-Path -LiteralPath "$sibling/.git")) { throw "Missing checkout at $sibling" }
    [void][IO.Directory]::CreateDirectory((Split-Path $cache -Parent))
    $tmp = "$cache.$([guid]::NewGuid())"
    try {
        git -C $sibling archive --format=zip "--output=$tmp.zip" $revision -- $Project @Files
        if ($LASTEXITCODE) { throw "Missing locked commit $revision in $sibling" }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [IO.Compression.ZipFile]::ExtractToDirectory("$tmp.zip", $tmp)
        # Prevent the nested project from picking up the consumer's own references.
        foreach ($file in 'Directory.Build.props','Directory.Build.targets') {
            if (!(Test-Path -LiteralPath "$tmp/$file")) { [IO.File]::WriteAllText("$tmp/$file", '<Project />') }
        }
        [IO.Directory]::Move($tmp, $cache)
    } finally {
        if (Test-Path -LiteralPath "$tmp.zip") { [IO.File]::Delete("$tmp.zip") }
    }
}

# Shared by build, test and package. All implicit MSBuild copy hooks stay disabled,
# including those in older checkouts and transitive project references.
function Invoke-BannerlordDotNet {
    param(
        [ValidateSet('build','test')][string]$Task,
        [string]$Project,
        [string]$Configuration = 'Release',
        [switch]$NoRestore,
        [string]$Filter,
        [ValidateSet('Auto','Development','Release','Historical')][string]$DependencyMode = 'Auto',
        [string]$ReleaseRoot,
        [string[]]$Properties
    )
    $temp = Join-Path $PWD '.tmp/dotnet-temp'
    if ((Get-ReplayLocks) -or
        ((Test-Path Standalone.props) -and !(Test-Path ../config/Bannerlord.Common.props) -and !$env:BannerlordGameRoot)) {
        $Properties = @($Properties) + @("-p:CustomBeforeDirectoryBuildProps=$PSScriptRoot/../config/Bannerlord.Common.props")
    }
    $Properties = @($Properties) + @(Get-DependencyProperties $DependencyMode $ReleaseRoot)
    [void][IO.Directory]::CreateDirectory($temp)
    $settings = @{
        TEMP = $temp
        TMP = $temp
        SkipBannerlordModuleCopy = 'true'
        DOTNET_SKIP_FIRST_TIME_EXPERIENCE = '1'
        DOTNET_CLI_TELEMETRY_OPTOUT = '1'
        MSBUILDDISABLENODEREUSE = '1'
    }
    $saved = @{}
    try {
        foreach ($key in $settings.Keys) {
            $saved[$key] = [Environment]::GetEnvironmentVariable($key)
            [Environment]::SetEnvironmentVariable($key, $settings[$key])
        }
        $arguments = @($Task,$Project,'-c',$Configuration,'-m:1','-nr:false',
            '-p:UseSharedCompilation=false','-p:SkipBannerlordModuleCopy=true') + @($Properties)
        if ($NoRestore) { $arguments += '--no-restore' }
        if ($Filter) { $arguments += @('--filter',$Filter) }
        if ($Task -eq 'test') { $arguments += @('--','RunConfiguration.TreatNoTestsAsError=true') }
        & dotnet @arguments
        if ($LASTEXITCODE) { throw "dotnet $Task failed for $Project ($LASTEXITCODE)" }
    } finally {
        foreach ($key in $saved.Keys) { [Environment]::SetEnvironmentVariable($key, $saved[$key]) }
    }
}

function Select-BannerlordModules([string[]]$Mods) {
    $modules = @(Get-ReleaseModules)
    foreach ($name in $Mods) {
        if ($name -notin $modules.Id) { throw "Unknown module '$name'. Available: $($modules.Id -join ', ')" }
    }
    $modules | Where-Object { !$Mods -or $_.Id -in $Mods } |
        Sort-Object Id
}
