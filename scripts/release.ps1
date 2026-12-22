#requires -Version 7.3
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Repository,
    [switch]$Draft
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Bannerlord.Provenance.ps1"
$root = Split-Path $PSScriptRoot
$environmentCommit = Get-CleanRevision $root
Push-Location -LiteralPath $Repository
try {
    $repo = $PWD.Path
    $sources = [ordered]@{}
    Add-ReleaseSource $sources $root $repo
    $head = $sources.Values[0].commit
    $module = Get-ReleaseModules $head
    $id = $module.Id
    $version = $module.VersionText.TrimStart('v','e')
    $record = "releases/$version.json"
    $directory = Join-Path $repo "artifacts/$version"
    $filename = "$id-$version.zip"
    $zip = Join-Path $directory $filename
    $metadata = Join-Path $directory release.json
    $tags = @("v$version",$module.Tag)
    if ($Draft) {
        $inventory = Read-ReleaseFile $record $head | ConvertFrom-Json
        $tag = $inventory.tag
        $commit = $inventory.commit
        if ($tag -cnotin $tags -or $inventory.id -cne $id -or $inventory.version -cne $version -or
            $commit -ne (Invoke-ReleaseGit @('rev-parse','HEAD^')) -or
            (Invoke-ReleaseGit @('diff','--name-only',$commit,$head,'--') | Join-String) -cne $record) {
            throw 'Draft from the metadata-only commit directly after the tagged source.'
        }
        if ($inventory.package.name -cne $filename -or
            (Get-FileHash -LiteralPath $zip).Hash -ne $inventory.package.sha256 -or
            (Get-FileHash -LiteralPath $metadata).Hash -ne $inventory.metadataSha256) {
            throw 'Release asset checksum mismatch.'
        }
        $full = Get-Content -LiteralPath $metadata -Raw | ConvertFrom-Json
        if ($full.commit -ne $commit -or $full.tag -cne $tag -or $full.id -cne $id -or
            $full.version -cne $version -or $full.package.name -cne $filename -or
            $full.package.sha256 -ne $inventory.package.sha256) {
            throw 'Release metadata does not identify this package and tag.'
        }
        Assert-OriginTag $tag $commit
        New-ReleaseDraft $tag $zip $metadata (Get-ReleaseBody $module $commit)
        return
    }

    if (!(Invoke-ReleaseGit @('branch','--show-current'))) { throw 'Check out a branch for the inventory commit.' }
    if ((Test-Path -LiteralPath $directory) -or (Test-Path -LiteralPath $record)) { throw 'Release output already exists.' }
    foreach ($file in $zip,$metadata) {
        git check-ignore -q -- $file
        if ($LASTEXITCODE) { throw 'Add /artifacts/ to the mod .gitignore before tagging.' }
    }
    $matchesAtHead = @(Invoke-ReleaseGit @('tag','--points-at',$head) | Where-Object { $_ -cin $tags })
    if ($matchesAtHead.Count -ne 1) { throw "Expected one version tag at HEAD ($tags)." }
    $tag = $matchesAtHead[0]
    Assert-OriginTag $tag $head
    $null = Get-ReleaseBody $module $head

    $stage = Join-Path ([IO.Path]::GetTempPath()) "bl-$([guid]::NewGuid().ToString('N').Substring(0,12))"
    $null = New-Item -ItemType Directory -Path $stage
    try {
        Copy-ReleaseSnapshot $root "$stage/env" $environmentCommit
        $workspace = "$stage/env"
        if (Test-Path "$root/config/local.props") {
            Copy-Item -LiteralPath "$root/config/local.props" -Destination "$workspace/config/local.props"
        }
        foreach ($source in $sources.Values) {
            Copy-ReleaseSnapshot "$root/$($source.repository)" "$workspace/$($source.repository)" $source.commit
        }
        $checkout = "$workspace/$($sources[$id].repository)"
        Push-Location -LiteralPath $checkout
        $previous = $env:CustomAfterMicrosoftCommonTargets
        try {
            . "$workspace/scripts/Bannerlord.Workspace.ps1"
            $native = Read-ModuleDescriptor (Join-Path (Get-BannerlordPaths).BannerlordModulesRoot 'Native/SubModule.xml')
            $sdk = dotnet --version
            if ($LASTEXITCODE) { throw 'Cannot identify .NET SDK.' }
            $env:CustomAfterMicrosoftCommonTargets = "$workspace/config/Bannerlord.Provenance.targets"
            & "$workspace/scripts/test.ps1" -Repository . -DependencyMode Development
            & "$workspace/scripts/package.ps1" -Repository . -DependencyMode Development -OutputDirectory "$stage/output"
        } finally {
            $env:CustomAfterMicrosoftCommonTargets = $previous
            Pop-Location
        }

        $references = [ordered]@{}
        foreach ($source in $sources.Values) {
            $references[$source.id] = @(Get-CompilerInputs "$workspace/$($source.repository)")
            if ((Get-CleanRevision "$root/$($source.repository)") -ne $source.commit) { throw 'Source changed during build.' }
        }
        if ((Get-CleanRevision $root) -ne $environmentCommit) { throw 'Environment changed during build.' }
        Assert-OriginTag $tag $head
        $output = "$stage/output"
        Rename-Item -LiteralPath "$output/$id.zip" -NewName $filename
        $inventory = [ordered]@{
            schemaVersion=1; id=$id; version=$version; tag=$tag; commit=$head
            environmentCommit=$environmentCommit; dotnetSdk=$sdk; nativeVersion=$native.Version
            configuration='Release'; dependencyMode='Development'
            dependencies=@($sources.Values | Where-Object { $_.id -ne $id })
            package=[ordered]@{ name=$filename; sha256=(Get-FileHash -LiteralPath "$output/$filename").Hash }
        }
        $full = $inventory + [ordered]@{ references=$references }
        $full | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath "$output/release.json" -Encoding utf8NoBOM
        $inventory.metadataSha256 = (Get-FileHash -LiteralPath "$output/release.json").Hash
        [void][IO.Directory]::CreateDirectory((Split-Path $directory))
        Copy-Item -LiteralPath $output -Destination $directory -Recurse
        [void][IO.Directory]::CreateDirectory((Join-Path $repo releases))
        $null = New-Item -ItemType File -Path $record -Value ($inventory | ConvertTo-Json -Depth 10)
        Invoke-ReleaseGit @('add','--',$record)
        Invoke-ReleaseGit @('commit','--only','-m',"Record $id $tag build",'--',$record)
        Write-Host "Local release prepared in $directory. Review the commit before pushing or running -Draft."
    } finally {
        $fullStage = [IO.Path]::GetFullPath($stage)
        if ((Split-Path $fullStage) -eq [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath()) -and
            (Split-Path $fullStage -Leaf) -cmatch '^bl-[0-9a-f]{12}$') {
            Remove-Item -LiteralPath $fullStage -Force -Recurse
        }
    }
} finally { Pop-Location }
