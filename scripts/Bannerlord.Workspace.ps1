# Read the same evaluated properties that project builds use. Requires .NET SDK 8+.
function Get-BannerlordPaths {
    $props = Join-Path $PSScriptRoot '..\config\Bannerlord.Common.props'
    $names = 'BannerlordGameRoot,BannerlordGameBin,BannerlordModulesRoot,BannerlordWorkshopRoot,UIExtenderExPath,MCMv5Path,HarmonyPath'
    $json = & dotnet msbuild $props -nologo "-getProperty:$names"
    if ($LASTEXITCODE) { throw "Could not evaluate $props" }
    return ($json -join [Environment]::NewLine | ConvertFrom-Json).Properties
}

function Invoke-BannerlordVerification {
    param([switch]$Test, [switch]$NoRestore, [Alias('AutomationRepository')][string]$CombinedRepository, [string]$WorkspaceRoot,
    [ValidateSet('Auto','Combined','Split')][string]$Layout = 'Auto')
    $paths = Get-BannerlordPaths
    if (!$paths.BannerlordGameBin -or !(Test-Path -LiteralPath (Join-Path $paths.BannerlordGameBin 'TaleWorlds.Core.dll'))) {
        throw 'Run scripts/setup.ps1 -GameRoot <installation> or set BannerlordGameRoot.'
    }
    . "$PSScriptRoot/Bannerlord.Build.ps1"
    $root = Split-Path -Parent $PSScriptRoot
    if (!$WorkspaceRoot) { $WorkspaceRoot = $root }
    $WorkspaceRoot = (Resolve-Path -LiteralPath $WorkspaceRoot).Path
    $catalog = @(Get-BannerlordCatalog $WorkspaceRoot $CombinedRepository -Layout $Layout)
    if (!$catalog.Count) { throw "No modules discovered in $WorkspaceRoot" }
    Write-Host "Selected modules in $WorkspaceRoot"
    $catalog | ForEach-Object { Write-Host "  $($_.Id) from $(Split-Path $_.Repository -Leaf)" }
    $common = @{ NoRestore=$NoRestore }
    foreach ($repo in Get-BannerlordBuildOrder $catalog) {
        $libraryChecks = Test-Path -LiteralPath (Join-Path $repo 'Test-Library.ps1')
        if (!$Test -or !$libraryChecks) { & "$PSScriptRoot/build.ps1" -Repository $repo @common }
        if (!$Test) { continue }
        $testRoot = Join-Path $repo 'tests'
        if ($libraryChecks -or ((Test-Path $testRoot) -and (Get-ChildItem $testRoot -Recurse -Filter '*.Tests.csproj'))) {
            & "$PSScriptRoot/test.ps1" -Repository $repo @common
        }
    }
    $verify = Join-Path $root 'workspace/verify.ps1'
    if ($Test -and (Test-Path -LiteralPath $verify)) {
        & $verify -Catalog $catalog -WorkspaceRoot $WorkspaceRoot -NoRestore:$NoRestore
    }
    Push-Location -LiteralPath (Join-Path $root 'tools/BannerlordInspector')
    $previous = $env:BANNERLORD_GAME_BIN
    try {
        Invoke-BannerlordDotNet build 'BannerlordInspector.csproj' @common
        if ($Test) {
            $env:BANNERLORD_GAME_BIN = $paths.BannerlordGameBin
            & .\bin\Release\net472\BannerlordInspector.exe --type TaleWorlds.Core.FormationClass --list
            if ($LASTEXITCODE) { throw 'Inspector lookup failed.' }
        }
    } finally {
        $env:BANNERLORD_GAME_BIN = $previous
        Pop-Location
    }
}

# Discover only direct sibling checkouts and their tracked manifests. The template
# and unrelated worktrees never become build inputs just because they exist.
function Get-BannerlordCatalog([string]$Root, [Alias('AutomationRepository')][string]$CombinedRepository, [string]$IncludeRepository,
        [ValidateSet('Auto','Combined','Split')][string]$Layout = 'Auto') {
    if ($Layout -eq 'Split' -and $CombinedRepository) { throw 'Choose Split or an explicit combined repository.' }
    $settings = "$PSScriptRoot/../workspace.json"
    $combinedName = if (Test-Path -LiteralPath $settings) {
        (Get-Content -Raw -LiteralPath $settings | ConvertFrom-Json).combinedRepository
    }
    $combined = if ($combinedName) { Join-Path $Root $combinedName }
    if ($CombinedRepository) { $combined = (Resolve-Path -LiteralPath $CombinedRepository).Path }
    if ($Layout -eq 'Combined' -or $CombinedRepository) {
        if (!$combined -or !(Test-Path "$combined/BannerlordMods.sln")) { throw "Missing combined solution in $combined" }
    }
    $folders = @(Get-ChildItem -LiteralPath $Root -Directory -Filter 'Bannerlord-*' |
        Where-Object { $_.Name -ne 'Bannerlord-Mod-Template' -and
            !(($CombinedRepository -or $Layout -eq 'Split') -and $_.Name -eq $combinedName) } |
        ForEach-Object { $_.FullName })
    if ($CombinedRepository) { $folders += (Resolve-Path -LiteralPath $CombinedRepository).Path }
    if ($IncludeRepository) { $folders += $IncludeRepository }
    $entries = foreach ($folder in $folders | Sort-Object -Unique) {
        if (!(Test-Path -LiteralPath (Join-Path $folder '.git'))) { continue }
        $files = git -C $folder ls-files -- SubModule.xml '*/SubModule.xml'
        if ($LASTEXITCODE) { throw "Cannot list manifests in $folder" }
        foreach ($file in $files | Where-Object { $_ -match '^([^/]+/)?SubModule\.xml$' }) {
            [xml]$xml = Get-Content -Raw -LiteralPath (Join-Path $folder $file)
            $directory = Split-Path (Join-Path $folder $file) -Parent
            $project = Join-Path $directory "$($xml.Module.Id.value).csproj"
            $external = @()
            $localIds = @()
            if (Test-Path -LiteralPath $project) {
                [xml]$msbuild = Get-Content -Raw -LiteralPath $project
                $external = @($msbuild.SelectNodes('//Reference[@BannerlordModule] | //BannerlordExternal') |
                    ForEach-Object { $_.BannerlordModule })
                $localIds = @($msbuild.SelectNodes('//ProjectReference') | ForEach-Object {
                    if ($_.BannerlordModule) { $_.BannerlordModule }
                    else { [IO.Path]::GetFileNameWithoutExtension($_.Include) }
                })
            }
            $dependencies = @($xml.SelectNodes('/Module/DependedModules/DependedModule') |
                Where-Object { $_.Optional -ne 'true' -and $_.Id -notin $external } | ForEach-Object { $_.Id })
            [pscustomobject]@{ Id=$xml.Module.Id.value; Repository=$folder; Dependencies=$dependencies
                Directory=$directory; LocalIds=$localIds; Version=$xml.Module.Version.value }
        }
    }
    # Deployment resolves its explicit repository and local dependencies separately.
    if ($IncludeRepository) { return $entries }
    $owned = @($entries | Where-Object Repository -eq $combined | ForEach-Object Id)
    foreach ($group in $entries | Group-Object Id) {
        $providers = @($group.Group)
        if ($group.Name -in $owned -and $providers.Count -eq 2) {
            # A selected combined checkout owns only the modules it still contains.
            $providers = @($providers | Where-Object Repository -eq $combined)
            Write-Verbose "Selected $combined for $($group.Name) over its individual checkout."
        }
        if ($providers.Count -ne 1) { throw "Duplicate module $($group.Name) in $($group.Group.Repository -join ', ')" }
        $providers[0]
    }
}

function Get-BannerlordBuildOrder($Catalog) {
    $remaining = @($Catalog.Repository | Sort-Object -Unique)
    while ($remaining.Count) {
        $ready = foreach ($repo in $remaining) {
            $owned = @($Catalog | Where-Object Repository -eq $repo)
            $requires = @($owned | ForEach-Object { $_.Dependencies } | Where-Object { $_ -notin $owned.Id })
            $blocked = $Catalog | Where-Object { $_.Id -in $requires -and $_.Repository -in $remaining }
            if (!$blocked) { $repo }
        }
        if (!$ready) { throw "Circular workspace dependencies among $remaining" }
        $ready
        $remaining = @($remaining | Where-Object { $_ -notin $ready })
    }
}

function Get-BannerlordInstallPlan($Catalog, [string]$Repository, [string[]]$Ids) {
    $Repository = (Resolve-Path -LiteralPath $Repository).Path
    $done = @{}
    $visiting = @{}
    function Visit-Module($Item) {
        if ($done.ContainsKey($Item.Id)) { return }
        if ($visiting[$Item.Id]) { throw "Circular dependency at $($Item.Id)" }
        $visiting[$Item.Id] = $true
        foreach ($dependency in $Item.Dependencies) {
            $matchesForId = @($Catalog | Where-Object Id -eq $dependency)
            if (!$matchesForId.Count) {
                if ($dependency -in $Item.LocalIds) {
                    throw "Missing source checkout for $dependency"
                }
                continue
            }
            $local = @($matchesForId | Where-Object Repository -eq $Item.Repository)
            if ($local.Count) { $matchesForId = $local }
            elseif ($matchesForId.Count -gt 1) {
                $matchesForId = @($matchesForId | Where-Object { !(Test-Path (Join-Path $_.Repository 'BannerlordMods.sln')) })
            }
            if ($matchesForId.Count -ne 1) { throw "Ambiguous dependency $dependency" }
            Visit-Module $matchesForId[0]
        }
        $done[$Item.Id] = $true
        $Item
    }
    foreach ($id in $Ids) {
        $item = @($Catalog | Where-Object { $_.Repository -eq $Repository -and $_.Id -eq $id })
        if ($item.Count -ne 1) { throw "Expected one module $id in $Repository" }
        Visit-Module $item[0]
    }
}
