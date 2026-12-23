#requires -Version 7.0
[CmdletBinding(SupportsShouldProcess)]
param([Parameter(Mandatory)][string]$Repository, [string]$CompareTo = 'HEAD~1', [switch]$Push, [switch]$Draft)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/Bannerlord.Provenance.ps1"
if ($Draft -and !$Push) { throw 'Automatic drafts require -Push.' }
Push-Location -LiteralPath $Repository
try {
    if (Invoke-ReleaseGit @('rev-parse','--show-prefix')) { throw 'Specify the repository root.' }
    $head = Invoke-ReleaseGit @('rev-parse','HEAD')
    # Finish every validation before creating the first tag.
    $plan = @(Get-ReleasePlan $CompareTo $head)
    if (!$plan.Count) { Write-Host 'No module releases.'; return }
    $notes = @{}
    if ($Draft) {
        foreach ($module in $plan) {
            $notes[$module.Tag] = Get-ReleaseBody $module $head
        }
    }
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
        if ($Draft) {
            foreach ($module in $plan) {
                New-ReleaseDraft $module.Tag $null $null $notes[$module.Tag]
            }
        }
    }
} finally { Pop-Location }
