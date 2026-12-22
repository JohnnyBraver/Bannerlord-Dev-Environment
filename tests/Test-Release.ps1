#requires -Version 7.3
$ErrorActionPreference = 'Stop'
$tools = Join-Path $PSScriptRoot '../scripts'
. "$tools/Bannerlord.Release.ps1"
$check = Join-Path $tools 'check-version-bump.ps1'
$tag = Join-Path $tools 'tag-release.ps1'
$package = Join-Path $tools 'package.ps1'
$temp = [IO.Directory]::CreateTempSubdirectory('bannerlord-release-').FullName

function Assert-Rejected([scriptblock]$Action, [string]$Pattern) {
    try { & $Action }
    catch { if ($_.Exception.Message -match $Pattern) { return }; throw }
    throw "Expected failure matching $Pattern"
}

function Save-Fixture {
    Invoke-ReleaseGit @('add','.')
    Invoke-ReleaseGit @('commit','-qm','fixture')
}

function Read-PackagedManifest([string]$Zip) {
    $archive = [IO.Compression.ZipFile]::OpenRead($Zip)
    try {
        $reader = [IO.StreamReader]::new($archive.GetEntry('Alpha/SubModule.xml').Open())
        try { return [xml]$reader.ReadToEnd() } finally { $reader.Dispose() }
    } finally { $archive.Dispose() }
}

function Write-Fixture([string]$Id, [string]$Version, [string]$Folder = $Id) {
    [void](New-Item -Force -Type Directory $Folder)
    Set-Content "$Folder/SubModule.xml" ('<Module><Id value="{0}"/><Version value="v{1}"/><SubModules><SubModule><DLLName value="{0}.dll"/></SubModule></SubModules></Module>' -f $Id,$Version)
    Set-Content "$Folder/$Id.csproj" @"
<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup><TargetFramework>net8.0</TargetFramework><Version>$Version</Version></PropertyGroup>
  <Target Name="Guard" BeforeTargets="Build">
    <Error Condition="'`$(SkipBannerlordModuleCopy)' != 'true'" Text="Deployment enabled" />
  </Target>
</Project>
"@
}

Push-Location $temp
try {
    Invoke-ReleaseGit @('init','--bare','-q','remote.git')
    Invoke-ReleaseGit @('init','-q','mods')
    Set-Location mods
    Invoke-ReleaseGit @('config','user.email','test@example.invalid')
    Invoke-ReleaseGit @('config','user.name','Release Test')
    Invoke-ReleaseGit @('config','commit.gpgSign','false')
    Invoke-ReleaseGit @('config','tag.gpgSign','false')
    Invoke-ReleaseGit @('config','core.autocrlf','false')
    Invoke-ReleaseGit @('remote','add','origin',(Join-Path $temp 'remote.git'))
    Write-Fixture Alpha 1.0.0
    Write-Fixture Beta 1.0.0
    Set-Content .gitignore @('**/bin/**','**/obj/**','.tmp/')
    Save-Fixture
    & $tag -Repository . -CompareTo ('0' * 40)
    Assert-Rejected { & $check -Repository . -BaseRef bogus } 'failed'
    Assert-Rejected { ConvertTo-ModuleVersion 'v1.2.3junk' } 'Invalid'
    if ((ConvertTo-ModuleVersion 'e1.0.0.10') -le (ConvertTo-ModuleVersion 'v1.0.0.9')) { throw 'Build ordering' }
    Write-Fixture Sample 1.0.0 docs/example
    Save-Fixture
    if (& $check -Repository . -BaseRef HEAD~1) { throw 'Documentation triggered a release' }
    $base = Invoke-ReleaseGit @('rev-parse','HEAD')
    Write-Fixture Alpha 1.1.0
    Set-Content Beta/Change.cs '// Changed'
    Save-Fixture
    Write-Fixture Beta 1.1.0
    Assert-Rejected { & $tag -Repository . -CompareTo $base } 'without a version increase'
    if (git tag -l) { throw 'Partial release' }
    [void](New-Item -Type Directory Alpha/GUI)
    Set-Content Alpha/GUI/panel.xml '<Panel/>'
    Save-Fixture
    & $tag -Repository . -CompareTo $base -WhatIf
    if (git tag -l) { throw 'WhatIf created tags' }
    & $tag -Repository . -CompareTo $base
    & $tag -Repository . -CompareTo $base -Push
    & $tag -Repository . -CompareTo $base -Push
    foreach ($name in 'Alpha','Beta') {
        if ((git --git-dir=../remote.git cat-file -t "$name-v1.1.0") -ne 'tag') { throw "Missing annotated tag $name" }
    }
    Set-Content Alpha/GUI/local.xml '<Scratch/>'
    $overrides = @{
        BannerlordGameRoot = 'Custom Game'
        BannerlordModulesRoot = 'Custom Modules'
        UIExtenderExPath = 'UI.dll'
        MCMv5Path = 'Options.dll'
    }
    $guard = @'
<Target Name="CheckOverrides" BeforeTargets="Build">
  <Error Condition="'$(BannerlordGameRoot)' != 'Custom Game' Or '$(BannerlordModulesRoot)' != 'Custom Modules' Or '$(UIExtenderExPath)' != 'UI.dll' Or '$(MCMv5Path)' != 'Options.dll'" Text="Lost path override" />
</Target>
'@
    $project = Get-Content Alpha/Alpha.csproj -Raw
    Set-Content Alpha/Alpha.csproj ($project.Replace('</Project>', "$guard</Project>"))
    $originalManifest = Get-Content Alpha/SubModule.xml -Raw
    $dependencies = @'
<DependedModules>
  <DependedModule Id="Native" DependentVersion="v1.4.6" />
  <DependedModule Id="Sandbox" Optional="true" />
  <DependedModule Id="ExampleDependency" DependentVersion="v0.5.1" />
</DependedModules>
'@
    Set-Content Alpha/SubModule.xml ($originalManifest.Replace('<SubModules>', "$dependencies<SubModules>"))
    $sourceHash = (Get-FileHash Alpha/SubModule.xml).Hash
    & $package -Repository . -Mods Alpha -OutputDirectory '../zip output' @overrides
    $zip = Join-Path $temp 'zip output/Alpha.zip'
    $archive = [IO.Compression.ZipFile]::OpenRead($zip)
    try {
        if (($archive.Entries.FullName -join ',') -ne 'Alpha/SubModule.xml,Alpha/bin/Win64_Shipping_Client/Alpha.dll,Alpha/GUI/panel.xml') {
            throw 'Unexpected package contents'
        }
    } finally { $archive.Dispose() }
    $deps = (Read-PackagedManifest $zip).Module.DependedModules.DependedModule
    if ($deps[0].HasAttribute('DependentVersion') -or $deps[1].HasAttribute('DependentVersion') -or
        $deps[2].DependentVersion -ne 'v0.5.1') { throw 'Default game version policy' }
    $preview = { & $package -Repository . -Mods Alpha -OutputDirectory '../zip output' -NoRestore @overrides }
    $policy = '<BannerlordGameVersionMode>Installed</BannerlordGameVersionMode><BannerlordMinGameVersion>1.5.6</BannerlordMinGameVersion><BannerlordMaxGameVersion>1.5.7</BannerlordMaxGameVersion>'
    Set-Content Alpha/Alpha.csproj ($project.Replace('</PropertyGroup>', "$policy</PropertyGroup>"))
    Assert-Rejected $preview 'Missing installed manifest'
    $installed = Join-Path $PWD 'Custom Modules'
    foreach ($folder in 'Native','SandBox') { [void][IO.Directory]::CreateDirectory("$installed/$folder") }
    Set-Content "$installed/Native/SubModule.xml" '<Module><Id value="Native"/><Version value="v1.5.6"/></Module>'
    $sandbox = "$installed/SandBox/SubModule.xml"
    Set-Content $sandbox '<Module><Id value="Sandbox"/><Version value="v1.5.8"/></Module>'
    Assert-Rejected $preview 'outside the supported'
    Set-Content $sandbox '<Module><Id value="Sandbox"/><Version value="v1.5.7"/></Module>'
    & $preview
    $deps = (Read-PackagedManifest $zip).Module.DependedModules.DependedModule
    if ($deps[0].DependentVersion -ne 'v1.5.6' -or $deps[1].DependentVersion -ne 'v1.5.7' -or
        $deps[1].Optional -ne 'true' -or $deps[2].DependentVersion -ne 'v0.5.1') { throw 'Installed game version policy' }
    if ((Get-FileHash Alpha/SubModule.xml).Hash -ne $sourceHash) { throw 'Modified source manifest' }
    Set-Content Alpha/SubModule.xml $originalManifest -NoNewline
    Set-Content Alpha/Alpha.csproj $project
    Add-Content .gitignore '/Custom Modules/'
    $before = (Get-FileHash $zip).Hash
    Set-Content Alpha/GUI/foreign.dll 'fixture'
    Invoke-ReleaseGit @('add','Alpha/GUI/foreign.dll')
    Assert-Rejected { & $package -Repository . -Mods Alpha -OutputDirectory '../zip output' @overrides } 'Unexpected asset'
    if ((Get-FileHash $zip).Hash -ne $before) { throw 'Damaged previous archive' }
    Assert-Rejected { & $package -Repository . -Mods Unknown } 'Unknown module'
    Set-Content Alpha/Alpha.csproj $project
    Set-Content README.md 'Further edits'
    Save-Fixture
    Assert-Rejected { & $tag -Repository . -CompareTo $base } 'already points'
    Write-Fixture ExampleLibrary 1.0.0 .
    Set-Content DEVELOPER.md '# Library contracts'
    Save-Fixture
    Assert-Rejected { & $check -Repository . -BaseRef HEAD~1 } 'CHANGELOG'
    Set-Content CHANGELOG.md @('## [v1.0.0]', 'Initial contract.')
    Save-Fixture
    $plan = @(& $check -Repository . -BaseRef HEAD~2)
    if ($plan.Count -ne 1 -or $plan[0].Tag -ne 'ExampleLibrary-v1.0.0') { throw 'Root module discovery' }
    Set-Content Test-Library.ps1 '# script only'
    Save-Fixture
    if (& $check -Repository . -BaseRef HEAD~1) { throw 'Script triggered a release' }
    $path = 'ExampleLibrary.csproj'
    $original = Get-Content $path -Raw
    $build = $original.Replace('</PropertyGroup>', '<OutputPath>local/</OutputPath></PropertyGroup>')
    Set-Content $path $build
    Save-Fixture
    if (& $check -Repository . -BaseRef HEAD~1) { throw 'Output path triggered a release' }
    & $tag -Repository . -CompareTo HEAD~1 -WhatIf
    $legacy = @'
<Project>
  <PropertyGroup><Version>1.0.0</Version><TargetFramework>net472</TargetFramework></PropertyGroup>
  <ItemGroup>
    <Reference Include="TaleWorlds.Core;TaleWorlds.CampaignSystem;TaleWorlds.Library;TaleWorlds.MountAndBlade;TaleWorlds.ObjectSystem;TaleWorlds.Localization" HintPath="old" Private="false" />
    <PackageReference Include="Microsoft.NETFramework.ReferenceAssemblies" Version="1.0.3" PrivateAssets="all" />
  </ItemGroup>
</Project>
'@
    Set-Content $path $legacy
    Save-Fixture
    $legacyBase = Invoke-ReleaseGit @('rev-parse','HEAD')
    $shared = '<Project><PropertyGroup><Version>1.0.0</Version></PropertyGroup><Import Project="$(BannerlordBuildProps)" /></Project>'
    Set-Content $path ($shared.Replace('</PropertyGroup>', '<UseMCM>true</UseMCM></PropertyGroup>'))
    Save-Fixture
    Assert-Rejected { & $check -Repository . -BaseRef $legacyBase } 'without a version increase'
    Set-Content $path $shared
    Set-Content Directory.Build.props '<Project />'
    Set-Content Standalone.props '<Project />'
    Save-Fixture
    if (& $check -Repository . -BaseRef $legacyBase) { throw 'Equivalent shared import triggered a release' }
    $baseline = Invoke-ReleaseGit @('rev-parse','HEAD')
    foreach ($change in '<PropertyGroup><TargetFramework>net8.0</TargetFramework></PropertyGroup>',
        '<ItemGroup><PackageReference Include="Other" Version="2.0.0" /></ItemGroup>',
        '<ItemGroup><Reference Include="Other" /></ItemGroup>',
        '<ItemGroup><Compile Remove="Logic.cs" /></ItemGroup>', '<Import Project="unknown.props" />') {
        Set-Content $path ($shared.Replace('</Project>', "$change</Project>"))
        Save-Fixture
        Assert-Rejected { & $check -Repository . -BaseRef $baseline } 'without a version increase'
    }
    Set-Content $path ($shared.Replace('</PropertyGroup>', '<OutputPath>new/</OutputPath></PropertyGroup>'))
    Set-Content Damage.cs '// Runtime change'
    Save-Fixture
    Assert-Rejected { & $check -Repository . -BaseRef $baseline } 'without a version increase'
    Set-Content ExampleLibrary.csproj '<Project><PropertyGroup><Version>1.2.0</Version></PropertyGroup></Project>'
    Save-Fixture
    Assert-Rejected { & $check -Repository . -BaseRef HEAD~1 } 'must match'
    Write-Host 'Release tooling tests passed.'
} finally {
    Pop-Location
    if ((Split-Path -Parent $temp) -ne [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -or
        (Split-Path -Leaf $temp) -notlike 'bannerlord-release-*') { throw "Unexpected temporary path $temp" }
    Remove-Item -LiteralPath $temp -Recurse -Force
}
