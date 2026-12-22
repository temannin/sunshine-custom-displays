# Tests the RuneLite mod installer's edits of Sunshine's apps.json and mods.json. It runs the real
# functions from mods\runelite\install.ps1 against temporary files. Changes no Sunshine or display
# settings, installs nothing and needs no administrator rights:
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\RuneLiteInstaller.Tests.ps1
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$installer = Join-Path $repo 'mods\runelite\install.ps1'
$root = Join-Path ([IO.Path]::GetTempPath()) ('vdd-installer-' + [guid]::NewGuid().ToString('N'))
$script:failed = 0
$script:case = 0

function Assert-Equal($Expected, $Actual, [string]$What) {
    if ($Expected -ceq $Actual) { Write-Host "ok   $What" } else {
        $script:failed++
        Write-Host "FAIL $What`n  expected: $Expected`n  actual:   $Actual" -ForegroundColor Red
    }
}
function Assert-Throws([scriptblock]$Block, [string]$What) {
    $threw = $false
    try { & $Block } catch { $threw = $true }
    Assert-Equal $true $threw $What
}
function Get-Json($Value) { return (ConvertTo-Json -InputObject $Value -Depth 20 -Compress) }
function Read-Json([string]$Path) { return (ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($Path))) }
function New-CasePath([string]$Name) {
    $script:case++
    $dir = Join-Path $root ('case{0}' -f $script:case)
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    return (Join-Path $dir $Name)
}
function Write-Fixture([string]$Path, [string]$Text) {
    [IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}
function Get-Backups([string]$Path) { return @(Get-ChildItem -Path "$Path.bak-*" -ErrorAction SilentlyContinue).Count }
function Get-Bytes([string]$Path) { return [IO.File]::ReadAllBytes($Path) }

# Load the installer's nested functions without running the installer.
$tokens = $null
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($installer, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors -and $parseErrors.Count -gt 0) { throw "mods\runelite\install.ps1 has syntax errors: $($parseErrors[0].Message)" }
$wanted = @('Write-Note', 'Write-Problem', 'Resolve-SunshineApps', 'Read-JsonObject', 'Save-JsonFile',
    'Get-RuneLiteDetachedCommand', 'Test-RuneLiteApp', 'Update-SunshineApps', 'Update-ModsConfig')
$functions = $ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)
foreach ($name in $wanted) {
    $match = @($functions | Where-Object { $_.Name -eq $name })
    if ($match.Count -ne 1) { throw "mods\runelite\install.ps1 does not define $name exactly once" }
    Invoke-Expression $match[0].Extent.Text
}
$runeLiteAppName = 'RuneLite'
$runeLiteLaunchArgument = '--launch=osrs_runelite'
$runeLiteModName = 'runelite-stretched-mode'
$Options = @{ SunshineAppsPath = $null; InstallDirectory = $root }

$launcher = 'C:\Program Files (x86)\Jagex Launcher\JagexLauncher.exe'
$command = '"C:\Program Files (x86)\Jagex Launcher\JagexLauncher.exe" --launch=osrs_runelite'
$sunshineApps = @'
{
  "env": { "PATH": "$(PATH);$(ProgramFiles(x86))\\Sunshine\\tools" },
  "apps": [
    { "name": "Desktop", "image-path": "desktop.png", "prep-cmd": [], "detached": [] },
    {
      "name": "Dave's <Game> & Co",
      "cmd": "C:\\Games\\game.exe --fast",
      "working-dir": "C:\\Games",
      "prep-cmd": [ { "do": "echo hi", "undo": "echo bye", "elevated": "true" } ],
      "image-path": "game.png"
    },
    { "name": "Steam Big Picture", "cmd": "", "detached": [ "steam://open/bigpicture" ], "auto-detach": "true" }
  ]
}
'@

try {
    New-Item -ItemType Directory -Path $root -Force | Out-Null

    # --- Resolve-SunshineApps
    $conf = New-CasePath 'sunshine.conf'
    $configDir = Split-Path -Parent $conf
    Write-Fixture $conf "sunshine_name = Host`n"
    Assert-Equal (Join-Path $configDir 'apps.json') (Resolve-SunshineApps $conf) 'apps.json beside sunshine.conf by default'
    Write-Fixture $conf "file_apps = my-apps.json`n"
    Assert-Equal (Join-Path $configDir 'my-apps.json') (Resolve-SunshineApps $conf) 'file_apps is relative to the config folder'
    Write-Fixture $conf "# file_apps = ignored.json`nfile_apps = D:\Elsewhere\apps.json`n"
    Assert-Equal 'D:\Elsewhere\apps.json' (Resolve-SunshineApps $conf) 'an absolute file_apps is used as is'
    $Options.SunshineAppsPath = 'E:\override.json'
    Assert-Equal 'E:\override.json' (Resolve-SunshineApps $conf) '-SunshineAppsPath wins'
    $Options.SunshineAppsPath = $null

    # --- Add the app to an existing apps.json
    $apps = New-CasePath 'apps.json'
    Write-Fixture $apps $sunshineApps
    $before = Read-Json $apps
    Assert-Equal $true (Update-SunshineApps $apps $launcher) 'adding the app reports a change'
    $after = Read-Json $apps
    Assert-Equal 1 (Get-Backups $apps) 'apps.json is backed up before the change'
    Assert-Equal $sunshineApps ([IO.File]::ReadAllText((Get-ChildItem -Path "$apps.bak-*")[0].FullName)) 'the backup is the original file'
    Assert-Equal 4 @($after.apps).Count 'one app was added'
    for ($i = 0; $i -lt 3; $i++) {
        Assert-Equal (Get-Json $before.apps[$i]) (Get-Json $after.apps[$i]) "existing app $($i + 1) is unchanged"
    }
    Assert-Equal (Get-Json $before.env) (Get-Json $after.env) 'env is unchanged'
    Assert-Equal 'RuneLite' $after.apps[3].name 'the new app is named RuneLite'
    Assert-Equal '' $after.apps[3].cmd 'Command is empty'
    Assert-Equal 1 @($after.apps[3].detached).Count 'one detached command'
    Assert-Equal $command $after.apps[3].detached[0] 'the Jagex Launcher line is a detached command'
    $bytes = Get-Bytes $apps
    Assert-Equal $false ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) 'apps.json is written without a BOM'

    # --- Idempotent
    $written = [IO.File]::ReadAllText($apps)
    Assert-Equal $false (Update-SunshineApps $apps $launcher) 'a second run reports no change'
    Assert-Equal $written ([IO.File]::ReadAllText($apps)) 'a second run leaves the file alone'
    Assert-Equal 1 (Get-Backups $apps) 'a second run makes no new backup'
    Assert-Equal 1 @((Read-Json $apps).apps | Where-Object { $_.name -eq 'RuneLite' }).Count 'still exactly one RuneLite app'

    # --- A different launcher path updates the entry
    $other = 'D:\Games\Jagex Launcher\JagexLauncher.exe'
    Assert-Equal $true (Update-SunshineApps $apps $other) 'a different launcher path is a change'
    $after = Read-Json $apps
    Assert-Equal 4 @($after.apps).Count 'updating adds no app'
    Assert-Equal ('"{0}" --launch=osrs_runelite' -f $other) $after.apps[3].detached[0] 'the detached command follows the launcher path'

    # --- Remove: only the app this installer added
    Assert-Equal $true (Update-SunshineApps $apps $null) 'removing reports a change'
    $after = Read-Json $apps
    Assert-Equal 3 @($after.apps).Count 'the RuneLite app is removed'
    for ($i = 0; $i -lt 3; $i++) {
        Assert-Equal (Get-Json $before.apps[$i]) (Get-Json $after.apps[$i]) "app $($i + 1) survives the removal"
    }
    Assert-Equal $false (Update-SunshineApps $apps $null) 'removing again reports no change'

    # --- A hand-made RuneLite app is updated in place, and kept on removal when it isn't ours
    $apps = New-CasePath 'apps.json'
    Write-Fixture $apps '{"apps":[{"name":"RuneLite","cmd":"\"C:\\Program Files (x86)\\Jagex Launcher\\JagexLauncher.exe\" --launch=osrs_runelite","image-path":"rl.png","output":"C:\\rl.log"},{"name":"Desktop"}]}'
    Assert-Equal $false (Update-SunshineApps $apps $null) 'a RuneLite app with a Command is not removed'
    Assert-Equal 2 @((Read-Json $apps).apps).Count 'the user''s own RuneLite app stays'
    Assert-Equal $true (Update-SunshineApps $apps $launcher) 'the manual RuneLite app is updated'
    $after = Read-Json $apps
    Assert-Equal 2 @($after.apps).Count 'no duplicate was added'
    Assert-Equal '' $after.apps[0].cmd 'Command moves out of cmd'
    Assert-Equal $command $after.apps[0].detached[0] 'and into detached'
    Assert-Equal 'rl.png' $after.apps[0].'image-path' 'its image is kept'
    Assert-Equal 'C:\rl.log' $after.apps[0].output 'its other settings are kept'
    Assert-Equal 'Desktop' $after.apps[1].name 'the other app is kept'

    # --- Single-app and empty files keep their arrays
    $apps = New-CasePath 'apps.json'
    Write-Fixture $apps '{"apps":[]}'
    Assert-Equal $true (Update-SunshineApps $apps $launcher) 'adding to an empty apps list works'
    Assert-Equal 1 @((Read-Json $apps).apps).Count 'the list has the one app'
    Assert-Equal $true ([IO.File]::ReadAllText($apps) -match '"apps":\s*\[') 'apps is still a JSON array'
    Assert-Equal $true ([IO.File]::ReadAllText($apps) -match '"detached":\s*\[') 'detached is a JSON array'
    Assert-Equal $true (Update-SunshineApps $apps $null) 'and removing the only app works'
    Assert-Equal $true ([IO.File]::ReadAllText($apps) -match '"apps":\s*\[\s*\]') 'leaving an empty JSON array'

    # --- Missing file, invalid file
    $apps = New-CasePath 'apps.json'
    Assert-Equal $false (Update-SunshineApps $apps $null) 'removing from a missing file is a no-op'
    Assert-Equal $false (Test-Path -LiteralPath $apps) 'and does not create it'
    Assert-Equal $true (Update-SunshineApps $apps $launcher) 'a missing apps file is created'
    Assert-Equal $command (Read-Json $apps).apps[0].detached[0] 'with the RuneLite app'
    Assert-Equal 0 (Get-Backups $apps) 'there is nothing to back up'
    $apps = New-CasePath 'apps.json'
    Write-Fixture $apps '{"apps": [ not json'
    Assert-Throws { Update-SunshineApps $apps $launcher } 'invalid JSON is refused'
    Assert-Equal '{"apps": [ not json' ([IO.File]::ReadAllText($apps)) 'and the file is left as it was'
    Assert-Equal 0 (Get-Backups $apps) 'without a backup'

    # --- mods.json
    $defaults = Join-Path (Join-Path $repo 'scripts') 'mods.json'
    $mods = New-CasePath 'mods.json'
    Copy-Item -LiteralPath $defaults -Destination $mods
    Assert-Equal $true (Update-ModsConfig $mods $true) 'enabling the mod is a change'
    $json = Read-Json $mods
    Assert-Equal $true $json.'runelite-stretched-mode'.enabled 'the mod is enabled'
    Assert-Equal 'RuneLite' $json.'runelite-stretched-mode'.apps[0] 'its apps list is unchanged'
    Assert-Equal 1 (Get-Backups $mods) 'mods.json is backed up'
    Assert-Equal $false (Update-ModsConfig $mods $true) 'enabling again is a no-op'
    Assert-Equal 1 (Get-Backups $mods) 'with no new backup'
    Assert-Equal $true (Update-ModsConfig $mods $false) 'disabling the mod is a change'
    Assert-Equal $false (Read-Json $mods).'runelite-stretched-mode'.enabled 'the mod is disabled'
    Assert-Equal $false (Update-ModsConfig $mods $false) 'disabling again is a no-op'

    $mods = New-CasePath 'mods.json'
    Write-Fixture $mods '{"runelite-stretched-mode":{"enabled":false,"apps":["RuneLite","Other"],"profile":"Main","runeliteDirectory":"D:\\rl"},"my-mod":{"enabled":true,"apps":[],"x":[1]}}'
    $original = Read-Json $mods
    Assert-Equal $true (Update-ModsConfig $mods $true) 'enabling keeps a customised entry'
    $json = Read-Json $mods
    Assert-Equal 'Main' $json.'runelite-stretched-mode'.profile 'profile is kept'
    Assert-Equal 'D:\rl' $json.'runelite-stretched-mode'.runeliteDirectory 'runeliteDirectory is kept'
    Assert-Equal 'Other' $json.'runelite-stretched-mode'.apps[1] 'the apps list is kept'
    Assert-Equal (Get-Json $original.'my-mod') (Get-Json $json.'my-mod') 'other mods are kept'

    $mods = New-CasePath 'mods.json'
    Write-Fixture $mods '{"my-mod":{"enabled":true}}'
    Assert-Equal $false (Update-ModsConfig $mods $false) 'disabling a missing entry is a no-op'
    Assert-Equal $true (Update-ModsConfig $mods $true) 'a missing entry is added'
    $json = Read-Json $mods
    Assert-Equal $true $json.'runelite-stretched-mode'.enabled 'enabled'
    Assert-Equal 'RuneLite' $json.'runelite-stretched-mode'.apps[0] 'for the RuneLite app'
    Assert-Equal $true $json.'my-mod'.enabled 'next to the existing mod'
    $mods = New-CasePath 'mods.json'
    Write-Fixture $mods '{"runelite-stretched-mode":5}'
    Assert-Throws { Update-ModsConfig $mods $true } 'a malformed entry is refused'

    # --- Test-RuneLiteApp
    Assert-Equal $true (Test-RuneLiteApp ([pscustomobject]@{ name = 'RuneLite'; cmd = ''; detached = @($command) })) 'our entry is recognised'
    Assert-Equal $false (Test-RuneLiteApp ([pscustomobject]@{ name = 'RuneLite'; cmd = $command })) 'an entry with a Command is not ours'
    Assert-Equal $false (Test-RuneLiteApp ([pscustomobject]@{ name = 'RuneLite'; detached = @('notepad.exe') })) 'another detached command is not ours'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
if ($script:failed) { Write-Host "$($script:failed) failed"; exit 1 }
Write-Host 'All passed'
