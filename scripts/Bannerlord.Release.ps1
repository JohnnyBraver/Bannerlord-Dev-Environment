# Shared by the local packaging command and the GitHub release workflow.
function Invoke-ReleaseGit {
    param([string[]]$Arguments)
    $result = & git -c core.quotepath=false @Arguments 2>&1
    if ($LASTEXITCODE) { throw "git $Arguments failed ($LASTEXITCODE) $result" }
    foreach ($line in $result) {
        if ($line -is [Management.Automation.ErrorRecord]) { Write-Verbose "$line" }
        else { $line }
    }
}

function ConvertTo-ModuleVersion([string]$Text) {
    if ($Text -cnotmatch '^[ve]?([0-9]+)\.([0-9]+)\.([0-9]+)(?:\.([0-9]+))?\z') {
        throw "Invalid module version '$Text'. Expected [v|e]major.minor.patch[.build]."
    }
    [version]::new([int]$Matches[1], [int]$Matches[2], [int]$Matches[3], [int]$Matches[4])
}

function Read-ReleaseFile([string]$Path, [string]$Revision) {
    if ($Revision) {
        $text = (Invoke-ReleaseGit @('show', "$($Revision):$Path")) -join [Environment]::NewLine
        return $text.TrimStart([char]0xFEFF)
    }
    Get-Content -Raw -LiteralPath $Path
}

function Get-ReleaseModules([string]$Revision) {
    $files = if ($Revision) {
        Invoke-ReleaseGit @('ls-tree','-r','--name-only',$Revision)
    } else {
        Invoke-ReleaseGit @('ls-files')
    }
    $manifests = @($files | Where-Object { $_ -cmatch '^([^/]+/)?SubModule\.xml$' })
    if (!$manifests.Count) { throw 'No tracked module manifest at the repository root or one level below.' }
    $seen = @{}
    foreach ($path in $manifests) {
        [xml]$manifest = Read-ReleaseFile $path $Revision
        $id = [string]$manifest.Module.Id.value
        $prefix = $path.Substring(0, $path.Length - 'SubModule.xml'.Length)
        if ($id -cnotmatch '^[A-Za-z][A-Za-z0-9_.-]*$' -or $id.Contains('..') -or
            ($prefix -and $prefix -cne "$id/") -or $seen.ContainsKey($id)) {
            throw "Invalid, mismatched or duplicate module ID '$id' in $path"
        }
        $seen[$id] = $true
        $project = "$prefix$id.csproj"
        if ($files -cnotcontains $project) { throw "Missing $project" }
        $text = [string]$manifest.Module.Version.value
        $version = ConvertTo-ModuleVersion $text
        [xml]$xml = Read-ReleaseFile $project $Revision
        foreach ($property in 'Version','AssemblyVersion','FileVersion') {
            $node = $xml.SelectSingleNode("/Project/PropertyGroup/$property")
            if (!$node -and $property -ne 'Version') { continue }
            if (!$node -or (ConvertTo-ModuleVersion $node.InnerText) -ne $version) {
                throw "$project $property must match $path $text"
            }
        }
        [pscustomobject]@{
            Id = $id
            Prefix = $prefix
            Project = $project
            Manifest = $path
            Version = $version
            Tag = "$id-$text"
            VersionText = $text
        }
    }
}

function Assert-LibraryNotes($Module, [string]$Revision, $PreviousFiles) {
    $files = @(Invoke-ReleaseGit @('ls-tree','-r','--name-only',$Revision))
    $legacy = "publish/$($Module.Id)_CHANGELOG.md"
    $knownFiles = $files + @($PreviousFiles)
    $library = 'DEVELOPER.md' -cin $knownFiles -or 'Test-Library.ps1' -cin $knownFiles
    $legacyLibrary = $legacy -cin $knownFiles -and @($files -cmatch '^([^/]+/)?SubModule\.xml$').Count -eq 1
    if (!$library -and !$legacyLibrary) { return }
    if ('CHANGELOG.md' -cin $files) {
        $path = 'CHANGELOG.md'
    } elseif ($legacy -cin $files) {
        $path = $legacy
    } else {
        throw 'Library releases require CHANGELOG.md.'
    }
    $notes = Read-ReleaseFile $path $Revision
    $heading = [regex]::Escape($Module.VersionText)
    $section = [regex]::Match($notes, "(?ms)^##[ \t]+\[?$heading\]?(?=[ \t\r\n]|$)[^\n]*\n(.*?)(?=^##[ \t]|\z)")
    if (!($section.Groups[1].Value -replace '(?m)^#.*$', '').Trim()) {
        throw "Expected release notes for $($Module.VersionText) in $path"
    }
}

# Compare committed XML as data. Never evaluate a mod's MSBuild code in the tag job.
# Unknown elements stay in the comparison. Normalize only known build plumbing.
function Get-ProjectReleaseInputs([xml]$Xml, [switch]$Migration) {
    $project = $Xml.DocumentElement
    $shared = $project.SelectSingleNode('Import[@Project="$(BannerlordBuildProps)"]')
    $references = @()
    $defaults = @{
        TargetFramework = 'net472'
        OutputType = 'Library'
        LangVersion = 'latest'
        Nullable = 'enable'
        ImplicitUsings = 'enable'
    }
    foreach ($comment in $Xml.SelectNodes('//comment()')) { [void]$comment.ParentNode.RemoveChild($comment) }
    if ($Migration -and $shared -and $shared.Attributes.Count -eq 1) {
        [void]$project.RemoveChild($shared)
        $references += 'package:Microsoft.NETFramework.ReferenceAssemblies:1.0.3'
        $references += 'TaleWorlds.Core','TaleWorlds.CampaignSystem','TaleWorlds.Library',
            'TaleWorlds.MountAndBlade','TaleWorlds.ObjectSystem','TaleWorlds.Localization'
    }
    foreach ($node in $project.SelectNodes('PropertyGroup[not(@*)]/*')) {
        $key = $node.LocalName
        $value = $node.InnerText
        if ($key -in 'BannerlordGameRoot','BannerlordGameBin','BannerlordWorkshopRoot','BannerlordModulesRoot','UIExtenderExPath',
                     'MCMv5Path','HarmonyPath','SkipBannerlordModuleCopy','CopyLocalLockFileAssemblies',
                     'AppendTargetFrameworkToOutputPath','OutputPath','BaseIntermediateOutputPath') {
            [void]$node.ParentNode.RemoveChild($node)
            continue
        }
        if (!$Migration -or $node.Attributes.Count) { continue }
        if ($defaults.ContainsKey($key) -and $value -ceq $defaults[$key]) {
            # The shared module import supplies these literal defaults.
        } elseif ($shared -and $key -eq 'BannerlordGameReferences') {
            $references += $value.Split(';')
        } elseif ($shared -and $key -eq 'UseMCM' -and $value -eq 'true') {
            $references += 'MCMv5'
        } elseif ($shared -and $key -eq 'UseUIExtenderEx' -and $value -eq 'true') {
            $references += 'Bannerlord.UIExtenderEx'
        } elseif ($shared -and $key -eq 'HarmonySource' -and $value -eq 'Installed') {
            $references += '0Harmony'
        } elseif ($shared -and $key -eq 'HarmonySource' -and $value -eq 'NuGet') {
            $references += 'package:Lib.Harmony:2.3.3'
        } else { continue }
        [void]$node.ParentNode.RemoveChild($node)
    }
    foreach ($item in $project.SelectNodes('ItemGroup[not(@*)]/*')) {
        if ($item.LocalName -in 'Reference','ProjectReference') {
            foreach ($path in $item.SelectNodes('HintPath')) { [void]$item.RemoveChild($path) }
            $item.RemoveAttribute('HintPath')
            if ($Migration -and $item.Private -eq 'false') {
                $item.RemoveAttribute('Private')
                foreach ($child in $item.SelectNodes('Private')) { [void]$item.RemoveChild($child) }
            }
            if (!$item.HasChildNodes) { $item.IsEmpty = $true }
            if (!$Migration -or $item.Attributes.Count -ne 1 -or !$item.Include -or $item.HasChildNodes) { continue }
            # A changed project reference can change runtime behavior.
            if ($item.LocalName -eq 'ProjectReference') { continue }
            $references += $item.Include.Split(';')
        } elseif ($Migration -and $item.OuterXml -match '^<PackageReference Include="(Lib\.Harmony|Microsoft\.NETFramework\.ReferenceAssemblies)" Version="([0-9.]+)"( PrivateAssets="all")? />$') {
            $references += "package:$($Matches[1]):$($Matches[2])"
        } else { continue }
        [void]$item.ParentNode.RemoveChild($item)
    }
    foreach ($target in $project.SelectNodes('Target[@Name="PostBuild" and @AfterTargets="PostBuildEvent"]')) {
        if ($Migration -and $target.SelectSingleNode('PropertyGroup/ModFolder') -and
            !$target.SelectSingleNode('*[not(self::PropertyGroup or self::ItemGroup or self::Copy or self::MakeDir or self::Exec)]') -and
            !($target.SelectNodes('Exec') | Where-Object { $_.Command -notlike 'xcopy *' })) {
            [void]$project.RemoveChild($target)
        }
    }
    foreach ($empty in $project.SelectNodes('*[self::ItemGroup or self::PropertyGroup][not(*) and not(@*)]')) {
        [void]$project.RemoveChild($empty)
    }
    $project.OuterXml + '|' + (($references | Sort-Object -CaseSensitive) -join ';')
}

function Get-ReleasePlan([string]$BaseRef, [string]$HeadCommit) {
    if ($BaseRef -match '^(0{40}|0{64})$') {
        Write-Host 'Initial push. No previous commit to compare or tag.'
        return
    }
    if ([string]::IsNullOrWhiteSpace($BaseRef)) { throw 'A comparison ref is required.' }
    $base = Invoke-ReleaseGit @('rev-parse','--verify','--end-of-options',"$BaseRef^{commit}")
    $changes = @(Invoke-ReleaseGit @('diff','--no-renames','--name-only',$base,$HeadCommit,'--'))
    $oldFiles = @(Invoke-ReleaseGit @('ls-tree','-r','--name-only',$base))
    foreach ($module in Get-ReleaseModules $HeadCommit) {
        if ($module.Prefix) {
            $relevant = $changes | Where-Object { $_.StartsWith($module.Prefix, [StringComparison]::Ordinal) }
        } else {
            # A root library shares its directory with tests, docs and release tooling.
            $relevant = $changes | Where-Object {
                $_ -notmatch '^(tests|scripts|docs|publish|\.github)/' -and
                $_ -match '(\.(cs|csproj|props|targets|resx)$|^SubModule\.xml$|^(GUI|ModuleData|AssetPackages|SceneObj|Sounds)/)'
            }
        }
        # Only exempt new bootstrap files alongside the initial root project migration.
        $migration = $false
        if ($module.Project -cin $changes -and $module.Project -cin $oldFiles) {
            [xml]$oldProject = Read-ReleaseFile $module.Project $base
            [xml]$newProject = Read-ReleaseFile $module.Project $HeadCommit
            $import = '/Project/Import[@Project="$(BannerlordBuildProps)"]'
            $migration = !$oldProject.SelectSingleNode($import) -and $newProject.SelectSingleNode($import)
            if ($migration -and !$module.Prefix) {
                $relevant = $relevant | Where-Object { $_ -notin 'Directory.Build.props','Standalone.props' -or $_ -cin $oldFiles }
            }
        }
        if (!$relevant) { continue }
        if (@($relevant).Count -eq 1 -and $relevant -ceq $module.Project -and $oldFiles -ccontains $module.Project) {
            $before = Get-ProjectReleaseInputs $oldProject -Migration:$migration
            $after = Get-ProjectReleaseInputs $newProject -Migration:$migration
            if ($before -ceq $after) {
                Write-Host "Build configuration only: $($module.Id)"
                continue
            }
        }
        if ($oldFiles -ccontains $module.Manifest) {
            [xml]$old = Read-ReleaseFile $module.Manifest $base
            $prior = ConvertTo-ModuleVersion $old.Module.Version.value
            if ($module.Version -le $prior) {
                throw "$($module.Id) changed without a version increase ($prior -> $($module.Version))."
            }
        }
        Assert-LibraryNotes $module $HeadCommit $oldFiles
        $module
    }
}
