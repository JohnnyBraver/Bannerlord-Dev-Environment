#requires -Version 7.0
[CmdletBinding(SupportsShouldProcess)]
param([Parameter(Mandatory)][string]$Repository, [string]$CompareTo = 'HEAD~1', [switch]$Push)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Bannerlord.Release.ps1"
Push-Location -LiteralPath $Repository
try {
    if (Invoke-ReleaseGit @('rev-parse','--show-prefix')) { throw 'Specify the repository root.' }
    $head = Invoke-ReleaseGit @('rev-parse','HEAD')
    # Finish every validation before creating the first tag.
    $plan = @(Get-ReleasePlan $CompareTo $head)
    if (!$plan.Count) { Write-Host 'No module releases.'; return }
    $pending = foreach ($module in $plan) {
        $tag = $module.Tag
        if (Invoke-ReleaseGit @('tag','--list',$tag)) {
            $target = Invoke-ReleaseGit @('rev-parse',"refs/tags/$tag^{commit}")
            if ($target -ne $head) { throw "Tag $tag already points to $target" }
        } else { $module }
    }
    $action = if ($Push) { 'Create annotated tags and push to origin' } else { 'Create local annotated tags' }
    if (!$PSCmdlet.ShouldProcess("$head ($($plan.Tag -join ', '))", $action)) { return }
    foreach ($module in $pending) {
        Invoke-ReleaseGit @('tag','-a',$module.Tag,'-m',"Release $($module.Id) version $($module.VersionText)",$head)
        Write-Host "Created $($module.Tag)"
    }
    if ($Push) {
        # Include existing same-commit tags so a failed push can be retried.
        $refs = @($plan | ForEach-Object { "refs/tags/$($_.Tag):refs/tags/$($_.Tag)" })
        Invoke-ReleaseGit (@('push','--atomic','--no-follow-tags','origin') + $refs)
    }
} finally { Pop-Location }
