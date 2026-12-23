# Checks that every mod in mods\catalog.json can be added and removed by the main installer. Runs each
# mod's install.ps1 as a script block in a PowerShell of its own, against temporary files, with its
# downloads and service calls replaced by stand-ins:
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\ModCatalog.Tests.ps1
# -ModInstaller, -Root and -Remove are used by the test itself, to run one installer.
param([string]$ModInstaller, [string]$Root, [switch]$Remove)
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot

if ($ModInstaller) {
    $install = Join-Path $Root 'install'
    function global:Invoke-WebRequest {
        param([switch]$UseBasicParsing, $TimeoutSec, $Uri, $OutFile)
        $file = Join-Path $repo ($Uri -replace '^https://raw\.githubusercontent\.com/[^/]+/[^/]+/[^/]+/', '')
        if ($OutFile) { Copy-Item -LiteralPath $file -Destination $OutFile } else { [pscustomobject]@{ Content = [IO.File]::ReadAllText($file) } }
    }
    function global:Get-Service { [CmdletBinding()] param($Name) }
    function global:Unblock-File { param($LiteralPath) }
    function global:Start-Process { throw 'The installer tried to start another process' }
    function global:Read-Host { param($Prompt) '' }
    $env:ProgramData = $Root
    # Stands in for the administrator check, so that the test needs no elevation.
    $text = [IO.File]::ReadAllText($ModInstaller).Replace('$p = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())', '').Replace('return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)', 'return $true')
    & ([scriptblock]::Create($text)) -Uninstall:$Remove -InstallDirectory $install -SunshineConfigPath (Join-Path $Root 'sunshine.conf') `
        -ServiceName 'SunshineService' -NoServiceRestart -Ref 'main' -Repository 'temannin/sunshine-custom-displays'
    Write-Output 'returned to the caller'
    exit 0
}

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
    $parameters = (Get-Command -Name $installer).Parameters
    foreach ($parameter in @('Uninstall', 'InstallDirectory', 'SunshineConfigPath', 'ServiceName', 'NoServiceRestart', 'Ref', 'Repository')) {
        Assert-True ($parameters.ContainsKey($parameter)) "${name}: install.ps1 takes -$parameter"
    }

    $root = Join-Path ([IO.Path]::GetTempPath()) ('vdd-catalog-' + [guid]::NewGuid().ToString('N'))
    $install = Join-Path $root 'install'
    $script = Join-Path (Join-Path $install 'mods') "$name.ps1"
    try {
        New-Item -ItemType Directory -Path (Join-Path $install 'mods') -Force | Out-Null
        foreach ($file in @('SunshineVdd.psm1', 'mods.json')) { Copy-Item -LiteralPath (Join-Path (Join-Path $repo 'scripts') $file) -Destination $install }
        [IO.File]::WriteAllText((Join-Path $root 'sunshine.conf'), "sunshine_name = Host`n")
        [IO.File]::WriteAllText((Join-Path $root 'apps.json'), '{"apps":[]}')
        $hostExe = (Get-Process -Id $PID).Path
        foreach ($removing in @($false, $true)) {
            $action = 'adding'
            $arguments = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath, '-ModInstaller', $installer, '-Root', $root)
            if ($removing) { $action = 'removing'; $arguments += '-Remove' }
            $output = @(& $hostExe @arguments) -join "`n"
            Assert-True ($output -like '*returned to the caller*' -and $output -notlike '*ERROR:*') "${name}: $action works and returns to the caller"
            Assert-True ((Test-Path -LiteralPath $script) -eq (-not $removing)) "${name}: the script is there after adding and gone after removing ($action)"
            $config = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText((Join-Path $install 'mods.json')))
            Assert-True (($config.$name.enabled -eq $true) -eq (-not $removing)) "${name}: mods.json has it on after adding and off after removing ($action)"
        }
    } finally {
        Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
    }
}
if ($script:failed) { Write-Host "$($script:failed) failed"; exit 1 }
Write-Host 'All passed'
