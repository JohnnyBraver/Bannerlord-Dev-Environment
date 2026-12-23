#requires -Version 7.3
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
. "$root/scripts/Bannerlord.Provenance.ps1"
$scratch = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetTempPath())
$temp = Join-Path $scratch "r-$([guid]::NewGuid().ToString('N').Substring(0,8))"
function Initialize-Fixture($Path) {
    Invoke-ReleaseGit @('init','-q','-b','main',$Path)
    Invoke-ReleaseGit @('-C',$Path,'config','user.name','Release Test')
    Invoke-ReleaseGit @('-C',$Path,'config','user.email','test@example.invalid')
    Invoke-ReleaseGit @('-C',$Path,'config','commit.gpgsign','false')
    Invoke-ReleaseGit @('-C',$Path,'add','.')
    Invoke-ReleaseGit @('-C',$Path,'commit','-qm','Fixture')
}
function Assert-Blocked($Message, [scriptblock]$Action) {
    try { & $Action } catch {
        if ("$_" -like "*$Message*") { return }
        throw
    }
    throw "Expected failure containing $Message"
}
$null = New-Item -ItemType Directory -Path $temp
try {
    foreach ($file in '.gitignore','Directory.Build.props','config','scripts') {
        Copy-Item -LiteralPath "$root/$file" -Destination $temp -Recurse
    }
    Initialize-Fixture $temp
    $run = "$temp/scripts/release.ps1"
    $lib = "$temp/Bannerlord-Plain-Example"
    $repo = "$temp/Bannerlord-Test-Mod"
    & "$root/scripts/new-mod.ps1" -Parent $temp -Id PlainExample -Name 'Plain Example'
    Initialize-Fixture $lib
    & "$root/scripts/new-mod.ps1" -Parent $temp -Id TestMod -Name 'Test Mod' -Local PlainExample
    Set-Content "$repo/CHANGELOG.md" "## Unreleased`nLater`n## [v0.1.0] - 2026-01-01`n### Added`nPlayer notes`n## v0.0.1`nOld"
    Initialize-Fixture $repo
    Invoke-ReleaseGit @('init','-q','--bare',"$temp/origin.git")
    Invoke-ReleaseGit @('-C',$repo,'remote','add','origin',"$temp/origin.git")
    Invoke-ReleaseGit @('-C',$repo,'tag','-a','v0.1.0','-m','Test')
    foreach ($path in "$temp/scripts/dirty.ps1","$lib/dirty","$repo/dirty") {
        Set-Content $path 'dirty'
        Assert-Blocked 'Dirty repository' { & $run -Repository $repo }
        Remove-Item -LiteralPath $path
    }
    Assert-Blocked 'Local and origin' { & $run -Repository $repo }
    Invoke-ReleaseGit @('-C',$repo,'push','-q','origin','main','v0.1.0')
    $original = Get-CleanRevision $repo
    & $run -Repository $repo
    $head = Get-CleanRevision $repo
    $files = @(Invoke-ReleaseGit @('-C',$repo,'diff','--name-only',$original,$head))
    if ($files.Count -ne 1 -or $files[0] -ne 'releases/0.1.0.json') { throw 'Unexpected commit' }
    $assets = "$repo/artifacts/0.1.0"
    $zip = "$assets/TestMod-0.1.0.zip"
    $json = "$assets/release.json"
    $raw = Get-Content $json -Raw
    $full = $raw | ConvertFrom-Json
    $record = Get-Content "$repo/releases/0.1.0.json" -Raw | ConvertFrom-Json
    if ($raw.Contains($root) -or $full.commit -ne $original -or !$full.references.PlainExample -or
        'TaleWorlds.Core.dll' -notin $full.references.TestMod.name -or
        $record.dependencies[0].commit -ne (Get-CleanRevision $lib) -or
        $record.package.sha256 -ne (Get-FileHash $zip).Hash -or
        $record.metadataSha256 -ne (Get-FileHash $json).Hash) { throw 'Invalid release provenance' }
    Assert-Blocked 'already exists' { & $run -Repository $repo }
    Assert-Blocked 'github.com origin' { & $run -Repository $repo -Draft }
    Add-Content $json ' '
    Assert-Blocked 'checksum mismatch' { & $run -Repository $repo -Draft }
    Set-Content $json $raw -NoNewline
    Add-Content $zip 'modified'
    Assert-Blocked 'checksum mismatch' { & $run -Repository $repo -Draft }
    Push-Location $repo
    try {
        function gh {
            $global:LASTEXITCODE = 0
            if ($args[0] -eq 'api') { return $existingRelease }
            if ($args[1] -eq 'upload') {
                if (($args -join ' ') -ne "release upload v0.1.0 $zip $json --repo github.com/example/test") { throw 'Wrong assets' }
                return 'Attached'
            }
            $notes = $input | Join-String
            if (($notes -replace "`r","").Trim() -ne "### Added`nPlayer notes" -or
                ($args -join ' ') -ne "release create v0.1.0 $assetArgs--repo github.com/example/test --draft --verify-tag --title v0.1.0 --notes-file -") {
                throw 'Wrong GitHub arguments or changelog section'
            }
            'Mock draft'
        }
        Invoke-ReleaseGit @('remote','set-url','origin','git@github.com:example/test.git')
        $body = Get-ReleaseBody (Get-ReleaseModules $original) $original
        if (Get-ReleasePlan $original $head) { throw 'Inventory triggered a version bump' }
        $existingRelease = $null
        $assetArgs = ''
        if ((New-ReleaseDraft v0.1.0 $null $null $body) -ne 'Mock draft') { throw 'Expected notes-only draft' }
        $assetArgs = "$zip $json "
        if ((New-ReleaseDraft v0.1.0 $zip $json $body) -ne 'Mock draft') { throw 'Expected draft' }
        $existingRelease = '{"tag_name":"v0.1.0","draft":true,"assets":[]}'
        if (New-ReleaseDraft v0.1.0 $null $null $body) { throw 'Expected idempotent retry' }
        if ((New-ReleaseDraft v0.1.0 $zip $json $body) -ne 'Attached') { throw 'Expected asset upload' }
        $existingRelease = '{"tag_name":"v0.1.0","draft":false,"assets":[]}'
        Assert-Blocked 'Already published' { New-ReleaseDraft v0.1.0 $zip $json $body }
        $existingRelease = '{"tag_name":"v0.1.0","draft":true,"assets":["release.json"]}'
        Assert-Blocked 'Asset already exists' { New-ReleaseDraft v0.1.0 $zip $json $body }
    } finally { Pop-Location }
    Write-Host 'Release record checks passed.'
} finally {
    if ((Split-Path $temp) -eq $scratch -and (Split-Path $temp -Leaf) -match '^r-[a-f0-9]{8}$') {
        Remove-Item -LiteralPath $temp -Recurse -Force
    }
}
