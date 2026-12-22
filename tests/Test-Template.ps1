#requires -Version 7.3
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
. "$root/scripts/Bannerlord.Workspace.ps1"
$scratch = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath())
$temp = Join-Path $scratch "t-$([guid]::NewGuid().ToString('N').Substring(0,12))"
$old = $env:BannerlordGameRoot
try {
    $env:BannerlordGameRoot = (Get-BannerlordPaths).BannerlordGameRoot
    [void][IO.Directory]::CreateDirectory($temp)
    # A separate parent with no common props exercises standalone fallback.
    Set-Content "$temp/Directory.Build.props" '<Project />'
    $new = "$root/scripts/new-mod.ps1"
    & $new -Id PlainExample -Name 'Plain Example' -Parent $temp
    & $new -Id SupplyPlanner -Name 'Food & Supplies' -Parent $temp -Localization -External Harmony,MCM,UIExtenderEx -Local PlainExample
    $repo = "$temp/Bannerlord-Supply-Planner"
    if (Test-Path "$repo/AGENTS.md") { throw 'Personal instructions leaked into generated module.' }
    [xml]$xml = Get-Content "$repo/SupplyPlanner/SubModule.xml" -Raw
    if ($xml.Module.Name.value -ne 'Food & Supplies' -or $xml.Module.DependedModules.DependedModule.Count -ne 6) { throw 'Template substitution failed' }
    $local = $xml.SelectSingleNode("//DependedModule[@Id='PlainExample']")
    if ($local.DependentVersion -ne 'v0.1.0') { throw 'Local dependency version did not come from the sibling manifest.' }
    $catalog = @(Get-BannerlordCatalog $temp)
    if ($catalog.Count -ne 2) { throw 'Discovery missed a generated repository' }
    try { & $new -Id SupplyPlanner -Name 'Duplicate' -Parent $temp; throw 'Overwrite allowed' }
    catch { if ($_.Exception.Message -notlike 'Destination exists:*') { throw } }
    & "$root/scripts/package.ps1" -Repository $repo -OutputDirectory "$temp/packages"
    $archive = [IO.Compression.ZipFile]::OpenRead("$temp/packages/SupplyPlanner.zip")
    try {
        if ('SupplyPlanner/ModuleData/Languages/strings.xml' -notin $archive.Entries.FullName -or
            @($archive.Entries.FullName -like '*.dll').Count -ne 1) { throw 'Unexpected package contents' }
    } finally { $archive.Dispose() }
    $before = git -C $repo diff --cached --raw
    & $new -Id SupplyPlanner -ExistingRepository $repo
    if ((git -C $repo diff --cached --raw) -join ',' -ne ($before -join ',') -or (git -C $repo diff --name-only)) {
        throw 'Adoption changed existing files'
    }
    # A dependency created by the same template also works as an installed
    # binary, even with a local checkout of the same ID still present.
    $release = "$temp/modules/PlainExample"
    $bin = "$release/bin/Win64_Shipping_Client"
    [void][IO.Directory]::CreateDirectory($bin)
    $plain = "$temp/Bannerlord-Plain-Example/PlainExample"
    Copy-Item "$plain/SubModule.xml" $release
    Copy-Item "$plain/bin/Release/PlainExample.dll" $bin
    $previous = $env:BannerlordModulesRoot
    try {
        $env:BannerlordModulesRoot = "$temp/modules"
        & $new -Id InstalledConsumer -Name 'Installed Consumer' -Parent $temp -External PlainExample
        $consumer = "$temp/Bannerlord-Installed-Consumer"
        $catalog = @(Get-BannerlordCatalog $temp)
        $plan = @(Get-BannerlordInstallPlan $catalog $consumer @('InstalledConsumer'))
        if ($plan.Count -ne 1 -or $plan[0].Id -ne 'InstalledConsumer') { throw 'Installed dependency entered deployment plan' }
        try {
            & $new -Id InvalidConsumer -Name 'Invalid' -Parent $temp -Local PlainExample -External PlainExample
            throw 'Duplicate accepted'
        } catch { if ($_ -notlike '*Duplicate dependency*') { throw } }
    } finally { $env:BannerlordModulesRoot = $previous }
    & $new -Id LocalConsumer -Name 'Local Consumer' -Parent $temp -Local Bannerlord-Plain-Example
    $consumer = "$temp/Bannerlord-Local-Consumer"
    $catalog = @(Get-BannerlordCatalog $temp)
    $plan = @(Get-BannerlordInstallPlan $catalog $consumer @('LocalConsumer'))
    if (($plan.Id -join ',') -ne 'PlainExample,LocalConsumer') { throw 'Local dependency order changed' }
    & "$root/scripts/build.ps1" -Repository $consumer -DependencyMode Development
    & "$root/scripts/test.ps1" -Repository $consumer -DependencyMode Release -ReleaseRoot "$temp/modules"
    Copy-Item "$repo/SupplyPlanner/bin/Release/SupplyPlanner.dll" "$bin/PlainExample.dll" -Force
    try {
        & "$root/scripts/build.ps1" -Repository $consumer -DependencyMode Release -ReleaseRoot "$temp/modules"
        throw 'Wrong assembly accepted'
    } catch { if ($_ -notlike '*Expected PlainExample, found*') { throw } }
    Write-Host 'Template checks passed.'
} finally {
    $env:BannerlordGameRoot = $old
    if ((Split-Path $temp) -eq $scratch -and (Split-Path $temp -Leaf) -match '^t-[a-f0-9]{12}$') {
        Remove-Item -LiteralPath $temp -Recurse -Force
    }
}
