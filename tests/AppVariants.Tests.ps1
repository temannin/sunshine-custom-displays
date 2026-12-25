# Tests the app-variants mod against temporary copies of Sunshine's files. Changes no Sunshine or display
# settings, restarts nothing and needs no administrator rights:
#   powershell.exe -NoProfile -File tests\AppVariants.Tests.ps1
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $repo 'scripts\SunshineVdd.psm1') -Force -DisableNameChecking
$root = Join-Path ([IO.Path]::GetTempPath()) ('vdd-variants-' + [guid]::NewGuid().ToString('N'))
$install = Join-Path $root 'install'
$mod = Join-Path $install 'mods\app-variants.ps1'
$modsPath = Join-Path $install 'mods.json'
$appsPath = Join-Path $root 'apps.json'
$conf = Join-Path $root 'sunshine.conf'
$script:failed = 0

function Assert-Equal($Expected, $Actual, [string]$What) {
    if ($Expected -ceq $Actual) { Write-Host "ok   $What" } else {
        $script:failed++
        Write-Host "FAIL $What`n  expected: $Expected`n  actual:   $Actual" -ForegroundColor Red
    }
}
function Write-Text([string]$Path, [string]$Text) { [IO.File]::WriteAllText($Path, $Text, (New-Object Text.UTF8Encoding($false))) }
function Read-Data([string]$Path) { return (ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($Path))) }
function Get-Names { return (@((Read-Data $appsPath).apps | ForEach-Object { $_.name }) -join '|') }
function Get-App([string]$Name) { return @((Read-Data $appsPath).apps | Where-Object { $_.name -ceq $Name })[0] }
function Save-Apps($Apps) {
    $data = Read-Data $appsPath
    $data.apps = @($Apps)
    Write-Text $appsPath (ConvertTo-Json -InputObject $data -Depth 20)
}
function New-Settings([string]$Json) {
    $settings = ConvertFrom-Json -InputObject $Json
    Add-Member -InputObject $settings -NotePropertyName 'sunshineConfigPath' -NotePropertyValue $conf
    return $settings
}
function Invoke-Mod([string]$Json = '{}', [string]$Phase = 'Sync') {
    return (& $mod -Phase $Phase -Settings (New-Settings $Json) 6>$null)
}

try {
    New-Item -ItemType Directory -Path (Join-Path $install 'mods') -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $repo 'mods\app-variants\app-variants.ps1') -Destination $mod
    $prep = @(
        [pscustomobject]@{ do = 'other.exe'; undo = '' },
        [pscustomobject]@{ do = 'run "C:\x\Connect-VirtualDisplay.ps1" -DisablePhysicalDisplays -StreamDisplay "IDVED11"'; undo = 'run "C:\x\Disconnect-VirtualDisplay.ps1"'; elevated = $true })
    Write-Text $conf ("sunshine_name = Host`nglobal_prep_cmd = " + (ConvertTo-Json -InputObject $prep -Compress) + "`n")
    $start = @'
{"env":{"A":"b"},"apps":[
  {"name":"Desktop","image-path":"desktop.png"},
  {"name":"Game","cmd":"game.exe","detached":["one.exe"],"prep-cmd":[{"do":"own.exe","undo":""}]},
  {"name":"Custom","exclude-global-prep-cmd":true}]}
'@
    Write-Text $appsPath $start
    Write-Text $modsPath '{"game-mod":{"enabled":true,"apps":["Game"]},"any-mod":{"enabled":true,"apps":[]},"hand":5}'
    $originals = ConvertTo-Json -InputObject (Read-Data $appsPath) -Depth 20 -Compress

    Assert-Equal $true (Invoke-Mod) 'the first sync changes the apps'
    Assert-Equal 'Desktop|Desktop (monitors on)|Game|Game (monitors on)|Custom' (Get-Names) 'each app gets a version, except one with its own display setup'
    $game = Get-App 'Game (monitors on)'
    Assert-Equal 'other.exe|run "C:\x\Connect-VirtualDisplay.ps1" -StreamDisplay "IDVED11"|own.exe' (@($game.'prep-cmd' | ForEach-Object { $_.do }) -join '|') 'it runs the global commands without switching the monitors off, then its own'
    Assert-Equal $true ($game.'exclude-global-prep-cmd' -and $game.'prep-cmd'[1].elevated) 'in place of the global ones, elevated as before'
    Assert-Equal 'game.exe|one.exe' "$($game.cmd)|$($game.detached -join ',')" 'and starts the same program'
    Assert-Equal 'Game|Game (monitors on)' ((Read-Data $modsPath).'game-mod'.apps -join '|') 'a mod for the app also runs for its version'
    Assert-Equal 0 @((Read-Data $modsPath).'any-mod'.apps).Count 'a mod for every app stays that way'

    $text = [IO.File]::ReadAllText($appsPath)
    Assert-Equal $false (Invoke-Mod) 'a second sync changes nothing'
    Assert-Equal $text ([IO.File]::ReadAllText($appsPath)) 'and leaves the file alone'

    # Sunshine sorts the apps and their properties by name when one is saved.
    $sorted = foreach ($app in @((Read-Data $appsPath).apps | Sort-Object name)) {
        $properties = [ordered]@{}
        foreach ($property in @($app.PSObject.Properties | Sort-Object Name)) { $properties[$property.Name] = $property.Value }
        [pscustomobject]$properties
    }
    Save-Apps $sorted
    Assert-Equal $false (Invoke-Mod) 'nor does it after Sunshine sorted the file'

    $apps = @((Read-Data $appsPath).apps)
    foreach ($app in $apps) { if ($app.name -eq 'Game') { $app.cmd = 'new.exe' } }
    Save-Apps ($apps + [pscustomobject]@{ name = 'Steam'; cmd = 'steam.exe' })
    Assert-Equal $true (Invoke-Mod) 'a changed and a new app are picked up'
    Assert-Equal 'new.exe|steam.exe' "$((Get-App 'Game (monitors on)').cmd)|$((Get-App 'Steam (monitors on)').cmd)" 'in their versions'

    Save-Apps @((Read-Data $appsPath).apps | Where-Object { @('Steam', 'Game') -notcontains $_.name })
    [void](Invoke-Mod)
    Assert-Equal 'Custom|Desktop|Desktop (monitors on)' (Get-Names) 'versions of deleted apps go away'
    Assert-Equal 'Game' ((Read-Data $modsPath).'game-mod'.apps -join '|') 'also from the mods'

    Save-Apps (@((Read-Data $appsPath).apps) + [pscustomobject]@{ name = 'Tool' } + [pscustomobject]@{ name = 'Tool (monitors on)'; cmd = 'mine.exe' })
    [void](Invoke-Mod '{"exclude":["Tool (monitors on)"]}')
    Assert-Equal 'mine.exe' (Get-App 'Tool (monitors on)').cmd 'an app of the same name that the mod did not make is left alone'
    [void](Invoke-Mod '{"exclude":["Desktop","Tool","Tool (monitors on)"]}')
    Assert-Equal 'Custom|Desktop|Tool|Tool (monitors on)' (Get-Names) 'excluded apps lose their versions'
    [void](Invoke-Mod '{"exclude":["Tool","Tool (monitors on)"],"variants":[{"suffix":"(one)","monitors":"one"},{"suffix":"(off)","monitors":"off"}]}')
    Assert-Equal 'Custom|Desktop|Desktop (one)|Tool|Tool (monitors on)' (Get-Names) 'a version that matches the global commands is skipped'
    Assert-Equal $true ((Get-App 'Desktop (one)').'prep-cmd'[1].do -like '*-KeepOnePhysicalDisplay') 'and another can keep one monitor on'

    Write-Text $appsPath $start
    [void](Invoke-Mod)
    Remove-Item -LiteralPath (Join-Path $install 'mods\app-variants.json')
    Assert-Equal $false (Invoke-Mod) 'versions made by hand in the same way are taken over'
    Assert-Equal $true (Invoke-Mod '{}' 'Remove') 'uninstalling removes them'
    Assert-Equal $originals (ConvertTo-Json -InputObject (Read-Data $appsPath) -Depth 20 -Compress) 'and leaves the original apps as they were'

    # Through the display scripts, which run mods in strict mode.
    $entry = New-Settings '{"enabled":true,"apps":[]}'
    Write-Text $modsPath (ConvertTo-Json -InputObject ([pscustomobject]@{ 'app-variants' = $entry }) -Depth 20)
    Invoke-VddMods -Phase Connect -ScriptDirectory $install -StateDirectory (Join-Path $root 'state')
    Assert-Equal 'Desktop|Game|Custom' (Get-Names) 'nothing happens when a session starts'
    Invoke-VddMods -Phase Disconnect -ScriptDirectory $install -StateDirectory (Join-Path $root 'state')
    Assert-Equal 'Desktop|Desktop (monitors on)|Game|Game (monitors on)|Custom' (Get-Names) 'the apps are synced when it ends'

    Write-Text $conf "sunshine_name = Host`n"
    $before = [IO.File]::ReadAllText($appsPath)
    $threw = $false
    try { [void](Invoke-Mod) } catch { $threw = $true }
    Assert-Equal $true ($threw -and $before -ceq [IO.File]::ReadAllText($appsPath)) 'without the display scripts it stops and changes nothing'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
if ($script:failed) { Write-Host "$($script:failed) failed"; exit 1 }
Write-Host 'All passed'
