#requires -Version 7.3
[CmdletBinding(DefaultParameterSetName='New')]
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Z][A-Za-z0-9]+$', Options='None')][string]$Id,
    [Parameter(Mandatory,ParameterSetName='New')][ValidateNotNullOrEmpty()][string]$Name,
    [Parameter(ParameterSetName='New')][Alias('Local')][string[]]$LocalDependency,
    [Parameter(ParameterSetName='New')][Alias('External','Dependencies')][string[]]$ExternalDependency,
    [Parameter(ParameterSetName='New')][switch]$Localization,
    [Parameter(ParameterSetName='New')][string]$Parent = (Split-Path $PSScriptRoot),
    [Parameter(Mandatory,ParameterSetName='Import')][string]$ExistingRepository
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Bannerlord.Dependencies.ps1"
$template = Join-Path $PSScriptRoot '../Bannerlord-Mod-Template'
$files = @(git -C $template ls-files)
$files = @($files | Where-Object {Test-Path -LiteralPath (Join-Path $template $_)})
if ($LASTEXITCODE -or 'ExampleMod/SubModule.xml' -notin $files) { throw 'Missing Bannerlord-Mod-Template checkout.' }
if ($Id -match '^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])$') { throw 'Reserved module ID.' }
if ($ExistingRepository) {
    $repo = (Resolve-Path -LiteralPath $ExistingRepository).Path
    $root = git -C $repo rev-parse --show-toplevel
    if ($LASTEXITCODE -or (Resolve-Path $root).Path -ne $repo) { throw 'Specify an extracted repository root.' }
    $manifest = Join-Path $repo "$Id/SubModule.xml"
    [xml]$existing = Get-Content -LiteralPath $manifest -Raw
    if ($existing.Module.Id.value -cne $Id) { throw 'Manifest ID mismatch.' }
    $Name = $existing.Module.Name.value
    $files = $files | Where-Object { $_ -in '.github/workflows/ci.yml','.gitignore','Directory.Build.props','Standalone.props' }
} else {
    if ($Name -match '[\r\n]' -or !$Name.Trim()) { throw 'Supply a single-line display name.' }
    $slug = $Id -creplace '([a-z0-9])([A-Z])','$1-$2' -creplace '([A-Z])([A-Z][a-z])','$1-$2'
    $repo = Join-Path (Resolve-Path -LiteralPath $Parent).Path "Bannerlord-$slug"
    if (Test-Path -LiteralPath $repo) { throw "Destination exists: $repo" }
    $catalog = @(Resolve-ModuleInputs $Parent $LocalDependency $ExternalDependency)
    if ($Id -in $catalog.Id) { throw "A module cannot depend on itself: $Id" }
    [void](New-Item -ItemType Directory -Path $repo)
    git -C $repo init -q -b main
    if ($LASTEXITCODE) { throw 'Cannot initialize new repository.' }
}
foreach ($file in $files) {
    if ($file -in 'TEMPLATE.md','AGENTS.md' -or $file -like '*.targets') { continue }
    $target = Join-Path $repo $file.Replace('ExampleMod',$Id)
    if (Test-Path -LiteralPath $target) { continue }
    $text = [IO.File]::ReadAllText((Join-Path $template $file))
    $display = if ($file.EndsWith('.xml')) { [Security.SecurityElement]::Escape($Name) } else { $Name }
    [void][IO.Directory]::CreateDirectory((Split-Path $target))
    [IO.File]::WriteAllText($target, $text.Replace('ExampleMod',$Id).Replace('Example Mod',$display))
}
if ($ExistingRepository) {
    Write-Host "Added missing build and CI files only. Review git status in $repo."
    return
}

$module = Join-Path $repo $Id
$projectPath = Join-Path $module "$Id.csproj"
$manifestPath = Join-Path $module 'SubModule.xml'
[xml]$project = Get-Content $projectPath -Raw
[xml]$manifest = Get-Content $manifestPath -Raw
foreach ($dep in $catalog) {
    $node = $manifest.CreateElement('DependedModule')
    $node.SetAttribute('Id',$dep.Id)
    if ($dep.Version) { $node.SetAttribute('DependentVersion',$dep.Version) }
    [void]$manifest.Module.DependedModules.AppendChild($node)
    if ($dep.Property) {
        $items = $project.CreateElement('ItemGroup')
        $external = $project.CreateElement('BannerlordExternal')
        $external.SetAttribute('Include',$dep.Id)
        $external.SetAttribute('BannerlordModule',$dep.Id)
        [void]$items.AppendChild($external)
        [void]$project.Project.AppendChild($items)
        $setting = $project.CreateElement($dep.Property)
        $setting.InnerText = $dep.Value
        [void]$project.Project.PropertyGroup.AppendChild($setting)
        continue
    }
    $items = $project.CreateElement('ItemGroup')
    if ($dep.Project) {
        $ref = $project.CreateElement('ProjectReference')
        $ref.SetAttribute('Include',"../../$($dep.Project)")
    } else {
        $ref = $project.CreateElement('Reference')
        $ref.SetAttribute('Include',$dep.Assembly)
        $ref.SetAttribute('HintPath','$(BannerlordModulesRoot)/' + $dep.Folder + '/bin/Win64_Shipping_Client/' + $dep.Assembly + '.dll')
    }
    $ref.SetAttribute('BannerlordModule',$dep.Id)
    $ref.SetAttribute('Private','false')
    [void]$items.AppendChild($ref)
    [void]$project.Project.AppendChild($items)
}
$project.Save($projectPath)
$manifest.Save($manifestPath)
if ($Localization) {
    $languages = Join-Path $module 'ModuleData/Languages'
    [void][IO.Directory]::CreateDirectory($languages)
    Set-Content "$languages/strings.xml" '<base type="string"><tags><tag language="English" /></tags><strings /></base>'
}
git -C $repo add -- .
if ($LASTEXITCODE) { throw "Cannot stage $repo" }
& "$PSScriptRoot/build.ps1" -Repository $repo
& "$PSScriptRoot/test.ps1" -Repository $repo
Write-Host "Verified $repo. Review the staged files before the first commit."
