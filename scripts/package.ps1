#requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Repository,
    [ValidateSet('Auto','Development','Release','Historical')][string]$DependencyMode = 'Auto',
    [string]$ReleaseRoot,
    [string[]]$Mods,
    [ValidateSet('Agnostic','Installed')][string]$GameVersionMode,
    [ValidateSet('Release','Debug')][string]$Configuration = 'Release',
    [switch]$NoRestore,
    [string]$OutputDirectory,
    [string]$BannerlordGameRoot,
    [string]$BannerlordModulesRoot,
    [string]$UIExtenderExPath,
    [string]$MCMv5Path
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Bannerlord.Release.ps1"
. "$PSScriptRoot/Bannerlord.Build.ps1"
. "$PSScriptRoot/Bannerlord.Manifest.ps1"
if ($OutputDirectory) {
    $OutputDirectory = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)
}
$properties = @()
foreach ($key in 'BannerlordGameRoot','BannerlordModulesRoot','UIExtenderExPath','MCMv5Path') {
    if ($PSBoundParameters[$key]) { $properties += "-p:$key=$($PSBoundParameters[$key])" }
}

function Write-ModuleArchive($Module, $OutputFiles, $Assets, $Destination) {
    $id = $Module.Id
    $Dll = $OutputFiles.Dll
    $assembly = [Reflection.AssemblyName]::GetAssemblyName($Dll)
    if ($assembly.Name -cne $id -or $assembly.Version -ne $Module.Version) {
        throw "Built assembly $assembly does not match $($Module.Tag)."
    }
    [xml]$xml = Get-Content -LiteralPath $OutputFiles.Manifest -Raw
    $declared = @($xml.SelectNodes('/Module/SubModules/SubModule/DLLName/@value') | ForEach-Object { $_.Value })
    if ($declared.Count -ne 1 -or $declared[0] -cne "$id.dll") { throw "Unexpected DLL declaration for $id." }
    $entries = [ordered]@{
        "$id/SubModule.xml" = $OutputFiles.Manifest
        "$id/bin/Win64_Shipping_Client/$id.dll" = $Dll
    }
    foreach ($file in $Assets) {
        $local = $file.Substring($Module.Prefix.Length)
        if ($local -match '\.(dll|exe|pdb|zip|user|log)$') { throw "Unexpected asset $file" }
        $entries["$id/$local"] = $file
    }
    $zip = Join-Path $Destination "$id.zip"
    $temp = Join-Path $Destination "$id.$([guid]::NewGuid()).tmp"
    try {
        $archive = [IO.Compression.ZipFile]::Open($temp, 'Create')
        try {
            foreach ($entry in $entries.GetEnumerator()) {
                $source = Get-Item -LiteralPath $entry.Value
                if ($source.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Linked asset $source" }
                [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $source.FullName, $entry.Key)
            }
        } finally { $archive.Dispose() }
        [IO.File]::Move($temp, $zip, $true)
        Write-Host "Packaged $($Module.Tag) at $zip"
    } finally {
        if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) }
    }
}

if ($ReleaseRoot) { $ReleaseRoot = (Resolve-Path -LiteralPath $ReleaseRoot).Path }
Push-Location -LiteralPath $Repository
try {
    if (Invoke-ReleaseGit @('rev-parse','--show-prefix')) { throw 'Specify the repository root.' }
    $selected = @(Select-BannerlordModules $Mods)
    if (!$OutputDirectory) { $OutputDirectory = Join-Path $PWD 'artifacts' }
    [void][IO.Directory]::CreateDirectory($OutputDirectory)
    $files = Invoke-ReleaseGit @('ls-files')
    foreach ($module in $selected) {
        $project = $module.Project
        Invoke-BannerlordDotNet build $project $Configuration -NoRestore:$NoRestore -Properties $properties -DependencyMode $DependencyMode -ReleaseRoot $ReleaseRoot
        $outputFiles = New-BannerlordManifest $module $Configuration $GameVersionMode $properties
        $assets = $files | Where-Object {
            $_.StartsWith($module.Prefix, [StringComparison]::Ordinal) -and
            $_.Substring($module.Prefix.Length) -cmatch '^(GUI|ModuleData|AssetPackages|SceneObj|Sounds)/'
        }
        Write-ModuleArchive $module $outputFiles $assets $OutputDirectory
    }
} finally { Pop-Location }
