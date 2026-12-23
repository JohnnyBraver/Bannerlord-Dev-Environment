. "$PSScriptRoot/Bannerlord.Release.ps1"
. "$PSScriptRoot/Bannerlord.Dependencies.ps1"

function Get-CleanRevision($Path) {
    if (Invoke-ReleaseGit @('-C',$Path,'rev-parse','--show-prefix')) { throw "Expected repository root at $Path" }
    if (Invoke-ReleaseGit @('-C',$Path,'status','--porcelain','--untracked-files=all','--ignore-submodules=none')) {
        throw "Dirty repository at $Path"
    }
    Invoke-ReleaseGit @('-C',$Path,'rev-parse','HEAD')
}

function Get-ReleaseBody($Module, $Commit) {
    $files = Invoke-ReleaseGit @('ls-tree','-r','--name-only',$Commit)
    $path = 'CHANGELOG.md',"publish/$($Module.Id)_CHANGELOG.md" | Where-Object { $_ -cin $files } | Select-Object -First 1
    if (!$path) { throw 'Missing tracked changelog.' }
    $number = [regex]::Escape($Module.VersionText.TrimStart('v','e'))
    $sections = [regex]::Matches((Read-ReleaseFile $path $Commit), "(?ms)^##[ \t]+\[?[ve]?$number\]?(?=[ \t\r\n]|$)[^\n]*\n(.*?)(?=^##[ \t]|\z)")
    if ($sections.Count -ne 1 -or !($sections[0].Groups[1].Value -replace '(?m)^#.*$', '').Trim()) {
        throw "Expected one nonempty $number section in $path"
    }
    $sections[0].Groups[1].Value.Trim()
}

function Assert-OriginTag($Tag, $Commit) {
    $ref = "refs/tags/$Tag"
    $local = Invoke-ReleaseGit @('rev-parse','--verify',"$ref^{commit}")
    $refs = @{}
    foreach ($line in Invoke-ReleaseGit @('ls-remote','--tags','origin',$ref,"$ref^{}")) {
        $hash,$name = $line -split "\t"
        $refs[$name] = $hash
    }
    if ($local -ne $Commit -or ($refs["$ref^{}"] ?? $refs[$ref]) -ne $Commit) {
        throw "Local and origin tags must both identify $Commit ($Tag)."
    }
}

function Add-ReleaseSource($Sources, $Root, $Path, $ExpectedId) {
    if ((Split-Path $Path) -ne $Root) { throw "Expected a direct child of the environment at $Path" }
    Push-Location -LiteralPath $Path
    try {
        $commit = Get-CleanRevision $Path
        $modules = @(Get-ReleaseModules $commit)
        if ($modules.Count -ne 1) { throw 'Release records require a single-module repository.' }
        $module = $modules[0]
        if ($ExpectedId -and $module.Id -cne $ExpectedId) { throw "Expected $ExpectedId at $Path" }
        if ($Sources.Contains($module.Id)) {
            if ($Sources[$module.Id].repository -ne (Split-Path $Path -Leaf)) { throw "Ambiguous module $ExpectedId" }
            return
        }
        $Sources[$module.Id] = [ordered]@{
            id=$module.Id; repository=(Split-Path $Path -Leaf); version=$module.VersionText; commit=$commit
        }
        $info = Read-ModuleDescriptor $module.Manifest
        $directory = Split-Path (Resolve-Path $module.Project).Path
        $project = [xml](Read-ReleaseFile $module.Project $commit)
        foreach ($lib in Get-LocalModuleProjects $info $directory $project @(Get-ReplayLocks)) {
            $parent = Invoke-ReleaseGit @('-C',(Split-Path $lib.Path),'rev-parse','--show-toplevel')
            Add-ReleaseSource $Sources $Root (Resolve-Path -LiteralPath $parent).Path $lib.Id
        }
    } finally { Pop-Location }
}

function Copy-ReleaseSnapshot($From, $To, $Commit) {
    Invoke-ReleaseGit @('clone','--quiet','--no-hardlinks','--no-checkout','--',$From,$To)
    Invoke-ReleaseGit @('-C',$To,'checkout','--quiet','--detach',$Commit)
}

function Get-CompilerInputs($Directory) {
    $rows = @(Get-ChildItem -LiteralPath $Directory -Recurse -Filter references.sha256 -File |
        Where-Object { $_.FullName -match '[/\\]obj[/\\]' } | Get-Content | Sort-Object -Unique)
    if (!$rows.Count) { throw "Missing compiler reference inventory under $Directory" }
    foreach ($row in $rows) {
        if ($row -notmatch '^([a-f0-9]{64}) ([^/\\:]+)$') { throw 'Invalid assembly inventory.' }
        [ordered]@{ name=$Matches[2]; sha256=$Matches[1] }
    }
}

function New-ReleaseDraft($Tag, $Zip, $Metadata, $Notes) {
    $url = Invoke-ReleaseGit @('remote','get-url','origin')
    if ($url -notmatch '^(?:https://github\.com/|git@github\.com:)([\w.-]+/[\w.-]+?)(?:\.git)?$') {
        throw 'Expected a github.com origin.'
    }
    $slug = $Matches[1]
    $assets = @(@($Zip, $Metadata) | Where-Object { $_ })
    if ($assets.Count -eq 1) { throw 'Both release assets are required.' }
    # Include drafts and older pages. Never overwrite a reviewed body or an uploaded file.
    $entries = gh api --hostname github.com --paginate "repos/$slug/releases?per_page=100" --jq '.[] | {tag_name,draft,assets:[.assets[].name]} | @json'
    if ($LASTEXITCODE) { throw 'Cannot inspect existing GitHub releases.' }
    $existing = @($entries | Where-Object { $_ } | ConvertFrom-Json | Where-Object { $_.tag_name -ceq $Tag })
    if ($existing.Count -gt 1) { throw "Multiple releases for $Tag" }
    if ($existing.Count) {
        if (!$assets.Count) { Write-Host "Leaving existing release $Tag unchanged."; return }
        if (!$existing[0].draft) { throw "Already published: $Tag" }
        foreach ($asset in $assets) {
            if ((Split-Path $asset -Leaf) -in $existing[0].assets) { throw "Asset already exists on $Tag" }
        }
        gh release upload $Tag @assets --repo "github.com/$slug"
        if ($LASTEXITCODE) { throw 'Upload failed. Check the draft for partial uploads.' }
        return
    }
    $Notes | gh release create $Tag @assets --repo "github.com/$slug" --draft --verify-tag --title $Tag --notes-file -
    if ($LASTEXITCODE) { throw 'Draft creation failed. Inspect GitHub for a partial draft before retrying.' }
}
