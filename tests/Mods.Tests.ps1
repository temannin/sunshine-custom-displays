# Tests Invoke-VddMods and the bundled mods against temporary files and a stand-in for the pointer
# speed. Changes no display, RuneLite or mouse settings and needs no administrator rights:
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Mods.Tests.ps1
$ErrorActionPreference = 'Stop'
$scripts = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts'
Import-Module (Join-Path $scripts 'SunshineVdd.psm1') -Force -DisableNameChecking
$root = Join-Path ([IO.Path]::GetTempPath()) ('vdd-mods-' + [guid]::NewGuid().ToString('N'))
$install = Join-Path $root 'install'
$state = Join-Path $root 'state'
$runelite = Join-Path $root 'runelite'
$profileFile = Join-Path $runelite 'profiles2\Main-42.properties'
$script:failed = 0
$env:SUNSHINE_APP_NAME = 'RuneLite'

function Assert-Equal($Expected, $Actual, [string]$What) {
    if ($Expected -ceq $Actual) { Write-Host "ok   $What" } else {
        $script:failed++
        Write-Host "FAIL $What`n  expected: $Expected`n  actual:   $Actual" -ForegroundColor Red
    }
}
function Set-Mod([bool]$Enabled) {
    @{ 'runelite-stretched-mode' = @{ enabled = $Enabled; apps = @('RuneLite'); profile = ''; runeliteDirectory = $runelite } } |
        ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $install 'mods.json') -Encoding UTF8
}
function Invoke-Phase([string]$Phase) { Invoke-VddMods -Phase $Phase -ScriptDirectory $install -StateDirectory $state }
function Get-Text { return [IO.File]::ReadAllText($profileFile) }

try {
    New-Item -ItemType Directory -Path $install, (Split-Path -Parent $profileFile) -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $install 'mods') -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path (Split-Path -Parent $scripts) 'mods\runelite\runelite-stretched-mode.ps1') -Destination (Join-Path $install 'mods')
    Copy-Item -LiteralPath (Join-Path $scripts 'mods.json') -Destination $install
    [IO.File]::WriteAllText((Join-Path $runelite 'profiles2\profiles.json'),
        '{"profiles":[{"id":-1,"name":"$rsprofile","active":false},{"id":7,"name":"Other","active":false},{"id":42,"name":"Main","active":true}]}')

    $off = "#RuneLite configuration`na.b=c\:d`nrunelite.stretchedmodeplugin=false`n"
    $on = "#RuneLite configuration`na.b=c\:d`nrunelite.stretchedmodeplugin=true`n"
    $unset = "#RuneLite configuration`na.b=c\:d`n"

    [IO.File]::WriteAllText($profileFile, $off)
    Invoke-Phase Connect
    Assert-Equal $off (Get-Text) 'the committed mods.json leaves RuneLite alone'

    Set-Mod $true
    $env:SUNSHINE_APP_NAME = 'Desktop'
    Invoke-Phase Connect
    Assert-Equal $off (Get-Text) 'launching another app does not run the mod'
    $env:SUNSHINE_APP_NAME = 'RuneLite'
    Invoke-Phase Connect
    Assert-Equal $on (Get-Text) 'connect turns Stretched Mode on'
    Invoke-Phase Connect
    Invoke-Phase Disconnect
    Assert-Equal $off (Get-Text) 'undo restores the original value after two connects'

    [IO.File]::WriteAllText($profileFile, $unset)
    Invoke-Phase Connect
    Assert-Equal $on (Get-Text) 'connect adds a missing key'
    Set-Mod $false
    Invoke-Phase Disconnect
    Assert-Equal $unset (Get-Text) 'undo removes it again, even if the mod was turned off mid-stream'
    Assert-Equal 0 (@(Get-ChildItem -LiteralPath (Join-Path $state 'mods')).Count) 'no state is left'
    Assert-Equal $false (Test-Path -LiteralPath "$profileFile.lck") 'no lock file is left'

    # A mod of the user's own, next to entries that were written by hand and leave settings out.
    $ran = Join-Path $root 'ran.txt'
    [IO.File]::WriteAllText((Join-Path $install 'mods\own.ps1'), "param(`$Phase, `$Settings, `$StatePath)`n[IO.File]::AppendAllText('$ran', `"`$Phase;`")")
    [IO.File]::WriteAllText((Join-Path $install 'mods.json'), '{"a":{},"b":5,"c":null,"own":{"enabled":true}}')
    $env:SUNSHINE_APP_NAME = 'Desktop'
    Invoke-Phase Connect
    Invoke-Phase Disconnect
    Assert-Equal 'Connect;Disconnect;' "$(if (Test-Path -LiteralPath $ran) { [IO.File]::ReadAllText($ran) })" 'a mod without an apps list runs for every app, whatever the other entries look like'
    $env:SUNSHINE_APP_NAME = 'RuneLite'

    Set-Mod $true
    Remove-Item -LiteralPath $profileFile
    Invoke-Phase Connect
    Write-Host 'ok   a failing mod does not throw'

    # --- pointer-speed, with a stand-in for the Windows calls.
    Add-Type -TypeDefinition 'namespace SunshineVddMods { public static class PointerSpeed { public static int Value = 10; public static int Get() { return Value; } public static void Set(int speed) { Value = speed; } } }'
    Copy-Item -LiteralPath (Join-Path (Split-Path -Parent $scripts) 'mods\pointer-speed\pointer-speed.ps1') -Destination (Join-Path $install 'mods')
    $speedState = Join-Path $state 'mods\pointer-speed.json'
    function Set-SpeedMod([string]$Json) { [IO.File]::WriteAllText((Join-Path $install 'mods.json'), "{`"pointer-speed`":$Json}") }
    function Get-Speed { return [SunshineVddMods.PointerSpeed]::Value }
    $env:SUNSHINE_CLIENT_NAME = 'iPad'

    Copy-Item -LiteralPath (Join-Path $scripts 'mods.json') -Destination $install -Force
    Invoke-Phase Connect
    Assert-Equal 10 (Get-Speed) 'the committed mods.json leaves the pointer speed alone'

    Set-SpeedMod '{"enabled":true,"apps":[],"speed":14,"clients":["ipad"]}'
    Invoke-Phase Connect
    Assert-Equal 14 (Get-Speed) 'connect sets the pointer speed for a listed client'
    Invoke-Phase Connect
    Invoke-Phase Disconnect
    Assert-Equal 10 (Get-Speed) 'undo restores the original speed after two connects'
    Assert-Equal $false (Test-Path -LiteralPath $speedState) 'and leaves no state'

    Invoke-Phase Connect
    Set-SpeedMod '{"enabled":false}'
    Invoke-Phase Disconnect
    Assert-Equal 10 (Get-Speed) 'undo works if the mod was turned off mid-stream'

    Set-SpeedMod '{"enabled":true,"speed":14,"clients":["iPad"]}'
    Invoke-Phase Connect
    $env:SUNSHINE_CLIENT_NAME = 'TV'
    Invoke-Phase Connect
    Assert-Equal 10 (Get-Speed) 'another client gets the original speed, even if the last undo never ran'
    Set-SpeedMod '{"enabled":true}'
    Invoke-Phase Connect
    Assert-Equal 12 (Get-Speed) 'without settings it uses speed 12 for every client'
    [SunshineVddMods.PointerSpeed]::Value = 9
    Invoke-Phase Disconnect
    Assert-Equal 9 (Get-Speed) 'undo keeps a speed the user chose mid-stream'
    foreach ($bad in @('0', '21', '"fast"', '1.5')) {
        Set-SpeedMod "{`"enabled`":true,`"speed`":$bad}"
        Invoke-Phase Connect
        Assert-Equal 9 (Get-Speed) "speed $bad is refused"
    }
    Assert-Equal $false (Test-Path -LiteralPath $speedState) 'which leaves no state'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
if ($script:failed) { Write-Host "$($script:failed) failed"; exit 1 }
Write-Host 'All passed'
