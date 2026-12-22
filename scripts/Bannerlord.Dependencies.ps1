# Workspaces can supply mappings for historical source snapshots.
function Get-ReplayLocks([string]$Repository = $PWD.Path) {
    if (!(Test-Path -LiteralPath "$PSScriptRoot/historical-dependencies.json")) { return }
    $history = Get-Content -Raw "$PSScriptRoot/historical-dependencies.json" | ConvertFrom-Json
    $history.LockedProjects | Where-Object { Test-Path -LiteralPath (Join-Path $Repository $_.File) }
}

# Only third-party aliases are predefined. Local module identity and version
# come from the selected sibling's own manifest.
function Read-ModuleDescriptor([string]$Path) {
    [xml]$xml = Get-Content -LiteralPath $Path -Raw
    $id = [string]$xml.Module.Id.value
    $version = [string]$xml.Module.Version.value
    if ($id -notmatch '^[A-Za-z][A-Za-z0-9_.-]*$' -or $id.Contains('..') -or
        $version -notmatch '^[ve]?\d+\.\d+\.\d+(\.\d+)?$') { throw "Invalid module identity or version in $Path" }
    [pscustomobject]@{ Id=$id; Version=$version; Xml=$xml }
}

function Resolve-ModuleInputs($Parent, $Local, $External) {
    $aliases = Get-Content -Raw "$PSScriptRoot/../config/dependencies.json" | ConvertFrom-Json
    $seen = @{}
    $modulesRoot = $null
    if ($Local) {
        $candidates = foreach ($folder in Get-ChildItem -LiteralPath $Parent -Directory -Filter 'Bannerlord-*') {
            if ($folder.Name -eq 'Bannerlord-Mod-Template') { continue }
            $paths = @($folder.FullName) + @(Get-ChildItem -LiteralPath $folder.FullName -Directory | ForEach-Object FullName)
            foreach ($dir in $paths) {
                if (!(Test-Path -LiteralPath "$dir/SubModule.xml")) { continue }
                $info = Read-ModuleDescriptor "$dir/SubModule.xml"
                $file = "$dir/$($info.Id).csproj"
                if (!(Test-Path -LiteralPath $file)) { continue }
                [pscustomobject]@{ Id=$info.Id; Version=$info.Version; Repository=$folder.Name
                    Project=[IO.Path]::GetRelativePath($folder.Parent.FullName,$file).Replace('\','/') }
            }
        }
    }
    foreach ($name in $Local) {
        $found = @($candidates | Where-Object { $name -in $_.Id,$_.Repository,"$($_.Repository)/$($_.Id)" })
        if ($found.Count -ne 1) { throw "Expected one local module for '$name'. Use Repository/ModuleId to disambiguate." }
        $entry = $found[0]
        if ($seen[$entry.Id]) { throw "Duplicate dependency $($entry.Id)" }
        $seen[$entry.Id] = $true
        $entry
    }
    foreach ($name in $External) {
        $entry = $aliases | Where-Object { $name -in $_.Key,$_.Id }
        if (!$entry.Property) {
            $lookup = if ($entry) { $entry.Id } else { $name }
            if (!$modulesRoot) {
                . "$PSScriptRoot/Bannerlord.Workspace.ps1"
                $modulesRoot = (Get-BannerlordPaths).BannerlordModulesRoot
                if (!$modulesRoot) { throw 'Configure BannerlordModulesRoot for installed dependencies.' }
            }
            $found = @(foreach ($folder in Get-ChildItem -LiteralPath $modulesRoot -Directory) {
                $file = Join-Path $folder.FullName SubModule.xml
                if (!(Test-Path -LiteralPath $file)) { continue }
                try { [xml]$xml = Get-Content -Raw -LiteralPath $file }
                catch { if ($folder.Name -eq $lookup) { throw }; continue }
                if ($lookup -notin $folder.Name,$xml.Module.Id.value) { continue }
                $info = Read-ModuleDescriptor $file
                $dll = @($xml.SelectNodes('/Module/SubModules/SubModule/DLLName') | ForEach-Object value | Sort-Object -Unique)
                if ($dll.Count -ne 1 -or $dll[0] -notmatch '^[\w.-]+\.dll$') { throw "Expected one distinct module DLL in $file" }
                $path = Join-Path $folder.FullName "bin/Win64_Shipping_Client/$($dll[0])"
                if (!(Test-Path -LiteralPath $path)) { throw "Missing installed DLL $path" }
                [pscustomobject]@{ Id=$info.Id; Version=$info.Version; Folder=$folder.Name
                    Assembly=[IO.Path]::GetFileNameWithoutExtension($dll[0]) }
            })
            if ($found.Count -ne 1) { throw "Expected one installed module for '$name'." }
            $entry = $found[0]
        }
        if ($seen[$entry.Id]) { throw "Duplicate dependency $($entry.Id)" }
        $seen[$entry.Id] = $true
        $entry
    }
}

function Get-LocalModuleProjects($info, $moduleDir, $project, $locks) {
    $local = @(foreach ($ref in $project.SelectNodes('//ProjectReference')) {
        $id = if ($ref.BannerlordModule) { $ref.BannerlordModule } else { [IO.Path]::GetFileNameWithoutExtension($ref.Include) }
        if (!$ref.BannerlordModule -and $id -notin $info.Xml.Module.DependedModules.DependedModule.Id) { continue }
        [pscustomobject]@{ Id=$id; Path=[IO.Path]::GetFullPath((Join-Path $moduleDir $ref.Include)) }
    })
    foreach ($lock in $locks) {
        $path = Join-Path (Split-Path $PWD.Path -Parent) "$($lock.Repository)/$($lock.Id)/$($lock.Id).csproj"
        $local += [pscustomobject]@{Id=$lock.Id;Path=$path;Fixture=$lock.Fixture}
    }
    $local
}

function Get-DependencyProperties([string]$Mode, [string]$ReleaseRoot) {
    $locks = @(Get-ReplayLocks)
    $autoProject = $false
    if (!$Mode -or $Mode -eq 'Auto') {
        if (!$locks.Count) {
            # Unmarked repositories retain their existing MSBuild resolution.
            if (!(Test-Path Standalone.props) -or !(Test-Path .git)) { return }
            $autoProject = $true
            $Mode = 'Development'
        } else {
            $branch = git symbolic-ref -q --short HEAD
            if ($LASTEXITCODE -gt 1) { throw 'Cannot determine checkout state.' }
            $Mode = if ($branch -and !($locks | Where-Object ArchiveOnly)) { 'Development' } else { 'Historical' }
        }
    }
    if ($Mode -eq 'Historical') {
        if (!$locks.Count) { throw 'Historical mode requires a recorded dependency lock.' }
        foreach ($lock in $locks) {
            Restore-HistoricalProject $lock.File $lock.Cache $lock.Repository $lock.Id $lock.Files
        }
        return
    }
    if ($locks | Where-Object ArchiveOnly) { throw 'Use Historical for this archived dependency.' }
    $manifests = @(git ls-files -- SubModule.xml '*/SubModule.xml' | Where-Object { $_ -match '^([^/]+/)?SubModule\.xml$' })
    if ($autoProject -and $manifests.Count -ne 1) { return }
    if ($LASTEXITCODE -or $manifests.Count -ne 1) { throw "$Mode requires a single-module repository." }
    $info = Read-ModuleDescriptor $manifests[0]
    $owner = $info.Id
    $moduleDir = Split-Path (Resolve-Path $manifests[0]).Path
    [xml]$project = Get-Content -Raw -LiteralPath (Join-Path $moduleDir "$owner.csproj")
    if ($autoProject -and !$project.SelectSingleNode('//ProjectReference[@BannerlordModule]')) { return }
    $local = @(Get-LocalModuleProjects $info $moduleDir $project $locks)
    if ($locks.Count) { '-p:ReplayFixtures=true' }
    $sources = @()
    $binaries = @()
    foreach ($lib in $local) {
        $node = $info.Xml.SelectSingleNode("//DependedModule[@Id='$($lib.Id)']")
        if (!$node) { throw "Missing module declaration for $($lib.Id)" }
        $minimum = if ($node.DependentVersion) { [version]$node.DependentVersion.TrimStart('v','e') }
        if ($Mode -eq 'Release') {
            if (!$ReleaseRoot) {
                . "$PSScriptRoot/Bannerlord.Workspace.ps1"
                $ReleaseRoot = (Get-BannerlordPaths).BannerlordModulesRoot
            }
            if (!$ReleaseRoot) { throw 'Provide -ReleaseRoot pointing to the unpacked Modules directory.' }
            $path = Join-Path $ReleaseRoot "$($lib.Id)/bin/Win64_Shipping_Client/$($lib.Id).dll"
            if (!(Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing release assembly $path" }
            $identity = [Reflection.AssemblyName]::GetAssemblyName($path)
            if ($identity.Name -cne $lib.Id) { throw "Expected $($lib.Id), found $identity" }
            $version = $identity.Version
            $binaries += $path
        } else {
            if (!(Test-Path -LiteralPath $lib.Path)) { throw "Missing sibling project $($lib.Path)" }
            $dir = Split-Path $lib.Path
            $manifest = Read-ModuleDescriptor "$dir/SubModule.xml"
            if ($manifest.Id -cne $lib.Id) { throw "Unexpected module in $dir" }
            $version = [version]$manifest.Version.TrimStart('v','e')
            $sources += $lib.Path
            if ($lib.Fixture) { "-p:DevelopmentFixture=$dir" }
        }
        if ($minimum -and $version -lt $minimum) { throw "$owner requires $($lib.Id) $minimum or newer, found $version" }
    }
    if ($sources.Count -or $binaries.Count) {
        "-p:DependencyOwner=$owner"
        "-p:SiblingProjects=$($sources -join '|')"
        "-p:ReleaseAssemblies=$($binaries -join '|')"
        "-p:CustomAfterDirectoryBuildTargets=$PSScriptRoot/../config/Bannerlord.Dependencies.targets"
    }
}
