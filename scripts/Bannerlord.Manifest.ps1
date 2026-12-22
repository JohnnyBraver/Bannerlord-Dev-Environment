# Generate a distribution manifest without editing the Git-tracked source.
function Update-BannerlordGameDependencies {
    param(
        [xml]$Manifest,
        [ValidateSet('Agnostic','Installed')][string]$Mode = 'Agnostic',
        [string]$ModulesRoot,
        [string]$Minimum,
        [string]$Maximum
    )
    $folders = @{
        Native='Native'; SandBoxCore='SandBoxCore'; Sandbox='SandBox'
        StoryMode='StoryMode'; CustomBattle='CustomBattle'; Multiplayer='Multiplayer'
    }
    if ($Minimum -or $Maximum) {
        if ($Mode -ne 'Installed') { throw 'Game version bounds require Installed mode.' }
        if ($Minimum) { $min = ConvertTo-ModuleVersion $Minimum }
        if ($Maximum) { $max = ConvertTo-ModuleVersion $Maximum }
        if ($Minimum -and $Maximum -and $min -gt $max) { throw 'Invalid game version bounds.' }
    }
    $found = $false
    foreach ($dependency in $Manifest.SelectNodes('/Module/DependedModules/DependedModule')) {
        $id = $dependency.GetAttribute('Id')
        if (!$folders.ContainsKey($id)) { continue }
        $found = $true
        if ($Mode -eq 'Agnostic') {
            $dependency.RemoveAttribute('DependentVersion')
            continue
        }
        if (!$ModulesRoot) { throw 'Installed mode requires BannerlordModulesRoot or BannerlordGameRoot.' }
        $file = Join-Path $ModulesRoot "$($folders[$id])/SubModule.xml"
        if (!(Test-Path -LiteralPath $file -PathType Leaf)) { throw "Missing installed manifest for $id at $file" }
        $installed = [xml]::new()
        $installed.Load((Get-Item -LiteralPath $file).FullName)
        if ($installed.Module.Id.value -ne $id) { throw "Expected module $id in $file" }
        $text = [string]$installed.Module.Version.value
        $version = ConvertTo-ModuleVersion $text
        if (($Minimum -and $version -lt $min) -or ($Maximum -and $version -gt $max)) {
            throw "$id $text is outside the supported game version range [$Minimum, $Maximum]."
        }
        $dependency.SetAttribute('DependentVersion', $text)
    }
    if (!$found -and $Mode -eq 'Installed') { throw 'Installed mode requires a declared base game dependency.' }
}

function New-BannerlordManifest {
    param($Module, [string]$Configuration, [string]$GameVersionMode, [string[]]$Properties)
    $project = $Module.Project
    $names = 'TargetPath,ModuleDir,BannerlordModulesRoot,BannerlordGameRoot,BannerlordGameVersionMode,BannerlordMinGameVersion,BannerlordMaxGameVersion'
    $json = dotnet msbuild $project -nologo "-p:Configuration=$Configuration" "-getProperty:$names" @Properties
    if ($LASTEXITCODE) { throw "Cannot evaluate $project" }
    $settings = ($json -join [Environment]::NewLine | ConvertFrom-Json).Properties
    if (!$settings.TargetPath) { throw "Missing TargetPath for $project" }
    if (!$GameVersionMode) { $GameVersionMode = $settings.BannerlordGameVersionMode }
    if (!$GameVersionMode) { $GameVersionMode = 'Agnostic' }
    $root = $settings.BannerlordModulesRoot
    if (!$root -and $settings.BannerlordGameRoot) { $root = Join-Path $settings.BannerlordGameRoot 'Modules' }

    $source = Get-Item -LiteralPath $Module.Manifest
    if ($source.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Linked manifest $source" }
    $xml = [xml]::new()
    $xml.PreserveWhitespace = $true
    $xml.Load($source.FullName)
    Update-BannerlordGameDependencies -Manifest $xml -Mode $GameVersionMode -ModulesRoot $root -Minimum $settings.BannerlordMinGameVersion -Maximum $settings.BannerlordMaxGameVersion

    # The Data Library already stages a complete module. Other projects output a DLL.
    $folder = $settings.ModuleDir
    if (!$folder) { $folder = Split-Path -Parent $settings.TargetPath }
    $manifest = Join-Path (Get-Item -LiteralPath $folder).FullName 'SubModule.xml'
    if ($manifest -eq $source.FullName -or
        ((Get-Item -LiteralPath $manifest -Force -ErrorAction SilentlyContinue).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Unsafe generated manifest path $manifest"
    }
    $xml.Save($manifest)
    Write-Host "$($Module.Id) game dependencies: $GameVersionMode ($manifest)"
    [pscustomobject]@{ Manifest=$manifest; Dll=$settings.TargetPath }
}
