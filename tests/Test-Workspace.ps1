#requires -Version 7.3
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
. "$root/scripts/Bannerlord.Workspace.ps1"
. "$root/scripts/Bannerlord.Dependencies.ps1"
$temp = Join-Path $root ".tmp/catalog-$([guid]::NewGuid().ToString('N'))"

function Add-TestModule($Name, $Id, $Dependency) {
    $path = Join-Path $temp "Bannerlord-$Name"
    git init -q -b main $path
    if ($LASTEXITCODE) { throw "Cannot initialize $path" }
    $node = if ($Dependency) { "<DependedModule Id='$Dependency' />" }
    Set-Content "$path/SubModule.xml" "<Module><Id value='$Id'/><Version value='v1.2.3'/><DependedModules>$node</DependedModules></Module>"
    Set-Content "$path/$Id.csproj" '<Project />'
    git -C $path add -- SubModule.xml "$Id.csproj"
    if ($LASTEXITCODE) { throw "Cannot stage fixture $Name" }
}

function Assert-Rejected([scriptblock]$Action, [string]$Expected) {
    try { & $Action } catch { if ($_ -like "*$Expected*") { return }; throw }
    throw "Expected $Expected"
}

try {
    Add-TestModule Alpha Consumer Library
    Add-TestModule Zulu Library
    Add-TestModule Mod-Template Ignore
    $catalog = @(Get-BannerlordCatalog $temp -Layout Split)
    $order = @(Get-BannerlordBuildOrder $catalog)
    if ($order.Count -ne 2 -or (Split-Path $order[0] -Leaf) -ne 'Bannerlord-Zulu') { throw 'Incorrect order' }
    ($catalog | Where-Object Id -eq Library).Dependencies = @('Consumer')
    Assert-Rejected { Get-BannerlordBuildOrder $catalog } 'Circular'
    Add-TestModule Other Library
    Assert-Rejected { Get-BannerlordCatalog $temp -Layout Split } 'Duplicate module'
    Assert-Rejected { Resolve-ModuleInputs $temp @('Library') @() } 'Expected one local'
    $library = Resolve-ModuleInputs $temp @('Bannerlord-Zulu/Library') @()
    if ($library.Project -ne 'Bannerlord-Zulu/Library.csproj' -or $library.Version -ne 'v1.2.3') {
        throw 'Qualified module resolution failed'
    }
    Assert-Rejected { Get-BannerlordCatalog $temp -Layout Combined } 'Missing combined solution'
    Assert-Rejected { Get-BannerlordCatalog $temp -Layout Split -AutomationRepository $temp } 'Choose Split'
    Write-Host 'Workspace checks passed.'
} finally {
    if ((Split-Path $temp) -eq (Join-Path $root '.tmp') -and (Split-Path $temp -Leaf) -match '^catalog-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $temp -Recurse -Force
    }
}
