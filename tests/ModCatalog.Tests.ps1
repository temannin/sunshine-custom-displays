# Checks that every mod in mods\catalog.json can be added and removed by the main installer. Reads
# files of this repository only:
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\ModCatalog.Tests.ps1
$ErrorActionPreference = 'Stop'
$mods = Join-Path (Split-Path -Parent $PSScriptRoot) 'mods'
$script:failed = 0
function Assert-True($Condition, [string]$What) {
    if ($Condition) { Write-Host "ok   $What" } else {
        $script:failed++
        Write-Host "FAIL $What" -ForegroundColor Red
    }
}

$catalog = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText((Join-Path $mods 'catalog.json')))
Assert-True ($catalog.mods -is [array] -and $catalog.mods.Count -gt 0) 'the catalog lists mods'
foreach ($field in @('name', 'folder', 'title')) {
    $values = @($catalog.mods | ForEach-Object { $_.$field })
    Assert-True (@($values | Sort-Object -Unique).Count -eq $values.Count) "each $field is used once"
}
foreach ($folder in @(Get-ChildItem -LiteralPath $mods -Directory)) {
    Assert-True (@($catalog.mods | Where-Object { $_.folder -ceq $folder.Name }).Count -eq 1) "mods/$($folder.Name) is in the catalog"
}
foreach ($mod in $catalog.mods) {
    $name = $mod.name
    Assert-True ($name -cmatch '^[A-Za-z0-9][A-Za-z0-9_-]*\z' -and $mod.folder -cmatch '^[A-Za-z0-9][A-Za-z0-9_-]*\z') "${name}: name and folder have only letters, digits, - and _"
    foreach ($field in @('title', 'description')) {
        Assert-True ($mod.$field -is [string] -and $mod.$field.Trim() -and $mod.$field -notmatch '\p{C}') "${name}: the $field is one line of text"
    }
    Assert-True ("$($mod.description)".Length -le 100) "${name}: the description has at most 100 characters"
    $folder = Join-Path $mods $mod.folder
    foreach ($file in @("$name.ps1", 'install.ps1', 'README.md')) {
        Assert-True (Test-Path -LiteralPath (Join-Path $folder $file) -PathType Leaf) "${name}: mods/$($mod.folder)/$file exists"
    }
    $installer = Join-Path $folder 'install.ps1'
    if (-not (Test-Path -LiteralPath $installer)) { continue }
    $tokens = $null
    $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($installer, [ref]$tokens, [ref]$parseErrors)
    Assert-True (@($parseErrors).Count -eq 0) "${name}: install.ps1 has no syntax errors"
    $parameters = @()
    if ($ast.ParamBlock) { $parameters = @($ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath }) }
    foreach ($parameter in @('Uninstall', 'InstallDirectory', 'SunshineConfigPath', 'ServiceName', 'NoServiceRestart', 'Ref', 'Repository')) {
        Assert-True ($parameters -contains $parameter) "${name}: install.ps1 takes -$parameter"
    }
    # `exit` would close the main installer, which runs this file as a script block.
    $exits = $ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.ExitStatementAst] }, $true)
    Assert-True (@($exits).Count -eq 0) "${name}: install.ps1 does not use exit"
}
if ($script:failed) { Write-Host "$($script:failed) failed"; exit 1 }
Write-Host 'All passed'
