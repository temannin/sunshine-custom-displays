# Tests -StreamDisplay: runs Connect-VirtualDisplay.ps1, Disconnect-VirtualDisplay.ps1 and
# Set-StreamDisplay.ps1 against simulated displays (see SimulatedDisplays.ps1). Changes no display
# settings and needs no administrator rights:
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\StreamDisplay.Tests.ps1
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'SimulatedDisplays.ps1')
$sim = [SunshineVdd.Native]
$root = Join-Path ([IO.Path]::GetTempPath()) ('vdd-stream-' + [guid]::NewGuid().ToString('N'))
$install = Join-Path $root 'install'
$stateDirectory = Join-Path $root 'state'
$log = Join-Path $root 'test.log'
$vddSettings = Join-Path $root 'vdd_settings.xml'

$script:failed = 0
function Assert-Equal($Expected, $Actual, [string]$What) {
    if ($Expected -ceq $Actual) { Write-Host "ok   $What" } else {
        $script:failed++
        Write-Host "FAIL $What`n  expected: $Expected`n  actual:   $Actual" -ForegroundColor Red
    }
}

# The Virtual Display Driver device. $driver is $null when it is not installed.
$global:driver = $null
function global:Get-PnpDevice {
    [CmdletBinding()] param($Class, $InstanceId)
    if ($global:driver) { [pscustomobject]@{ HardwareID = @('Root\MttVDD'); FriendlyName = 'Virtual Display Driver'; InstanceId = 'ROOT\DISPLAY\0000'; Status = $global:driver } }
}
function global:Enable-PnpDevice {
    [CmdletBinding(SupportsShouldProcess)] param($InstanceId)
    $global:driver = 'OK'
    [SunshineVdd.Native]::Connected.Add('MTT1337')
    [SunshineVdd.Native]::Extend()
}
function global:Disable-PnpDevice {
    [CmdletBinding(SupportsShouldProcess)] param($InstanceId)
    $global:driver = 'Error'
    [void][SunshineVdd.Native]::Connected.Remove('MTT1337')
    if ([SunshineVdd.Native]::Database) { [SunshineVdd.Native]::Current = [SunshineVdd.Native]::Database } else { [SunshineVdd.Native]::Extend() }
}

$acer = 'XV272U'
$dummy = 'AOC28E850.HDR'
$dell = 'DELL'
$dummyModes = @('640x480@60', '640x480@75', '800x600@60', '800x600@75', '1024x768@60', '1024x768@75', '1280x720@60', '1280x800@60',
    '1760x990@60', '1760x990@120', '1920x1080@24', '1920x1080@60', '1920x1080@100', '1920x1080@120', '1920x1200@60', '2560x1440@60',
    '2560x1600@60', '3840x2160@30', '3840x2160@60', '4096x2160@60')

# Puts the simulated PC in a known state: $On is the current layout (which Windows also remembers) and
# $Connected the monitors that are plugged in.
function Reset-Pc([string[]]$On, [string[]]$Connected) {
    $sim::Monitors = @($acer, $dummy, $dell, 'MTT1337')
    $sim::DevicePaths.Clear()
    $sim::DevicePaths[$acer] = '\\?\DISPLAY#ACR06C1#5&1a2b3c&0&UID4352#{e6f07b5f-ee97-4a90-b076-33f57bf4eaa7}'
    $sim::DevicePaths[$dummy] = '\\?\DISPLAY#IDVED11#5&1a2b3c&0&UID4353#{e6f07b5f-ee97-4a90-b076-33f57bf4eaa7}'
    $sim::DevicePaths[$dell] = '\\?\DISPLAY#DELA0A3#5&1a2b3c&0&UID4354#{e6f07b5f-ee97-4a90-b076-33f57bf4eaa7}'
    $sim::DevicePaths['MTT1337'] = '\\?\DISPLAY#MTT1337#1&28a6823a&0&UID256#{e6f07b5f-ee97-4a90-b076-33f57bf4eaa7}'
    $sim::Modes[$dummy] = $dummyModes
    $sim::Modes['MTT1337'] = @('2560x1600@60')
    $sim::Rates.Clear()
    $sim::RejectedModes.Clear()
    $sim::Scales.Clear()
    $sim::FailAbovePaths = 99
    $sim::RefuseLayouts = 0
    $sim::Connected = [Collections.Generic.List[string]]$Connected
    $sim::Current = $sim::Layout($On)
    $sim::Database = $sim::Current
    $global:driver = $null
    Remove-Item -LiteralPath $stateDirectory, $log -Recurse -Force -ErrorAction SilentlyContinue
}

function Invoke-Script([string]$Name, [hashtable]$Parameters) {
    & (Join-Path $install $Name) @Parameters *> $null
    return $LASTEXITCODE
}
function Connect([int]$Width = 1920, [int]$Height = 1080, [double]$RefreshRate = 60, [hashtable]$With = @{ StreamDisplay = 'IDVED11' }) {
    return (Invoke-Script 'Connect-VirtualDisplay.ps1' (@{ Width = $Width; Height = $Height; RefreshRate = $RefreshRate; StateDirectory = $stateDirectory
                LogPath = $log; NoEscapeRecovery = $true; DisplayWaitSeconds = 1; VddSettingsPath = $vddSettings } + $With))
}
function Disconnect([hashtable]$With = @{ StreamDisplay = 'IDVED11' }) {
    return (Invoke-Script 'Disconnect-VirtualDisplay.ps1' (@{ StateDirectory = $stateDirectory; LogPath = $log; DisplayWaitSeconds = 1; DesktopAccessWaitSeconds = 0 } + $With))
}
function Set-Stream([hashtable]$With) { return (Invoke-Script 'Set-StreamDisplay.ps1' (@{ LogPath = $log } + $With)) }
function Get-Now { return $sim::Describe($sim::Current) }
function Get-Remembered { return $sim::Describe($sim::Database) }
function Test-Log([string]$Text) { return [bool](Select-String -LiteralPath $log -SimpleMatch $Text -Quiet) }
function Get-Mode([int]$Width, [int]$Height, [int]$RefreshRate) {
    $m = @(Get-VddClosestModes -Modes $dummyModes -Width $Width -Height $Height -RefreshRate $RefreshRate)[0]
    return "$($m.Width)x$($m.Height)@$($m.RefreshRate)"
}

try {
    New-Item -ItemType Directory -Path $install -Force | Out-Null
    foreach ($f in 'Connect-VirtualDisplay.ps1', 'Disconnect-VirtualDisplay.ps1', 'Set-StreamDisplay.ps1', 'scaling.json', 'mods.json') {
        Copy-Item -LiteralPath (Join-Path (Split-Path -Parent $module) $f) -Destination $install
    }
    # The scripts insist on administrator rights, which the simulation doesn't need.
    $check = 'return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)'
    $moduleText = [IO.File]::ReadAllText($module)
    if (-not $moduleText.Contains($check)) { throw 'Could not find the administrator check in SunshineVdd.psm1' }
    $moduleText = $moduleText.Replace('$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())', '').Replace($check, 'return $true')
    [IO.File]::WriteAllText((Join-Path $install 'SunshineVdd.psm1'), $moduleText)
    [IO.File]::WriteAllText($vddSettings, '<vdd_settings><resolutions></resolutions></vdd_settings>')
    Import-Module (Join-Path $install 'SunshineVdd.psm1') -Force -DisableNameChecking

    $acerOn = "$acer 0 2560 1440 0 0"
    $dummyOn = "$dummy 1 1920 1080 2560 0"
    $dellOn = "$dell 2 1920 1080 -1920 0"
    $acerOnly = "$acer 2560x1440 (0,0)"

    # --- Which mode is closest to the client's
    foreach ($case in @(
            @('the client mode itself', 1920, 1080, 120, '1920x1080@120'), @('the resolution at the highest rate below', 2560, 1440, 120, '2560x1440@60'),
            @('the lowest rate above', 1920, 1080, 90, '1920x1080@100'), @('4K at 60 Hz', 3840, 2160, 120, '3840x2160@60'),
            @('3440x1440 ultrawide', 3440, 1440, 60, '2560x1440@60'), @('2560x1080 ultrawide', 2560, 1080, 60, '1920x1080@60'),
            @('3840x1600 ultrawide', 3840, 1600, 60, '2560x1440@60'), @('5120x1440 super ultrawide', 5120, 1440, 60, '2560x1440@60'),
            @('Steam Deck', 1280, 800, 90, '1280x800@60'), @('iPad 4:3', 2732, 2048, 120, '2560x1600@60'), @('iPad 11', 2388, 1668, 120, '2560x1600@60'),
            @('phone', 2400, 1080, 120, '1920x1080@120'), @('MacBook 14', 3024, 1964, 60, '2560x1600@60'), @('5K', 5120, 2880, 60, '3840x2160@60'),
            @('laptop', 1366, 768, 60, '1280x720@60'), @('smaller than every mode', 480, 272, 60, '640x480@60'))) {
        Assert-Equal $case[4] (Get-Mode $case[1] $case[2] $case[3]) "closest mode: $($case[0]) $($case[1])x$($case[2])@$($case[3])"
    }
    Assert-Equal 59 (@(Get-VddClosestModes -Modes '1920x1080@59', '1920x1080@75' -Width 1920 -Height 1080 -RefreshRate 60)[0].RefreshRate) 'closest mode: 59 Hz counts as 60 Hz'
    Assert-Equal 0 (@(Get-VddClosestModes -Modes @() -Width 1920 -Height 1080 -RefreshRate 60).Count) 'closest mode: none without modes'

    # --- After installing
    Reset-Pc $acerOn, $dummyOn $acer, $dummy
    $listed = ConvertFrom-Json -InputObject (& (Join-Path $install 'Set-StreamDisplay.ps1') -List -Json -LogPath $log)
    Assert-Equal 'ACR06C1 XV272U; IDVED11 AOC28E850.HDR' (@($listed | ForEach-Object { "$($_.MonitorId) $($_.Name)" }) -join '; ') 'the monitors can be listed'
    $readable = (& (Join-Path $install 'Set-StreamDisplay.ps1') -List *>&1 | ForEach-Object { "$_" }) -join "`n"
    Assert-Equal $true ($readable -match 'IDVED11\s+AOC28E850\.HDR\s+on, 1920x1080') 'the readable list has monitor ID, name and state'
    Assert-Equal $false ($readable -like '*device path*') 'and no device path while the IDs differ'
    Reset-Pc $acerOn $acer, $dummy, $dell
    $sim::DevicePaths[$dell] = $sim::DevicePaths[$dummy].Replace('UID4353', 'UID4354')
    $readable = (& (Join-Path $install 'Set-StreamDisplay.ps1') -List *>&1 | ForEach-Object { "$_" }) -join "`n"
    Assert-Equal $true ($readable.Contains("use its device path: $($sim::DevicePaths[$dell])")) 'a shared monitor ID comes with the device path'
    Reset-Pc $acerOn, $dummyOn $acer, $dummy
    foreach ($name in 'IDVED11', 'idved11', 'AOC28E850.HDR', 'AOC*', $sim::DevicePaths[$dummy]) {
        Assert-Equal 0 (Set-Stream @{ Find = $true; Name = $name }) "the dummy plug is found by '$name'"
    }
    Assert-Equal 1 (Set-Stream @{ Find = $true; Name = '\\.\DISPLAY2' }) 'but not by a name that can change'
    Assert-Equal 1 (Set-Stream @{ Find = $true; Name = '*' }) 'a value that matches two monitors is refused'
    Assert-Equal 0 (Set-Stream @{ Off = $true; Name = 'IDVED11' }) 'installing turns it off: success'
    Assert-Equal $acerOnly (Get-Now) 'installing turns it off'
    Assert-Equal $acerOnly (Get-Remembered) 'and Windows remembers it off'
    Assert-Equal 0 (Set-Stream @{ On = $true; Name = 'IDVED11' }) 'uninstalling turns it on: success'
    Assert-Equal "$dummy 1920x1080 (2560,0); $acerOnly" (Get-Now) 'uninstalling turns it on'
    Assert-Equal (Get-Now) (Get-Remembered) 'and Windows remembers it on'

    Reset-Pc "$dummy 1 1920 1080 0 0", "$acer 0 2560 1440 1920 0", "$dell 2 1920 1080 4480 0" $acer, $dummy, $dell
    [void](Set-Stream @{ Off = $true; Name = 'IDVED11' })
    Assert-Equal "$dell 1920x1080 (2560,0); $acerOnly" (Get-Now) 'turning off a primary dummy plug makes the monitor next to it primary'
    Reset-Pc "$dummy 1 1920 1080 0 0" $acer, $dummy
    [void](Set-Stream @{ Off = $true; Name = 'IDVED11' })
    Assert-Equal "$acer 1920x1080 (0,0)" (Get-Now) 'turning off the only active display turns the real monitor on'
    Reset-Pc $acerOn, "$dummy 0 2560 1440 0 0" $acer, $dummy
    [void](Set-Stream @{ Off = $true; Name = 'IDVED11' })
    Assert-Equal $acerOnly (Get-Now) 'a duplicated dummy plug is turned off'

    # --- A session, without Virtual Display Driver
    Reset-Pc $acerOn $acer, $dummy
    Assert-Equal 0 (Connect 2560 1600 60) 'connect succeeds without Virtual Display Driver'
    Assert-Equal "$dummy 2560x1600 (0,0); $acer 2560x1440 (-2560,0)" (Get-Now) 'the dummy plug is primary in the client mode, next to the monitor'
    Assert-Equal $acerOnly (Get-Remembered) 'Windows does not remember the stream layout, so a restart leaves the dummy plug off'
    Assert-Equal 4 ($sim::Scales[1]) 'scaling follows scaling.json (200%)'
    Assert-Equal 0 (Disconnect) 'undo succeeds'
    Assert-Equal $acerOnly (Get-Now) 'undo turns the dummy plug off'
    Assert-Equal $acerOnly (Get-Remembered) 'and Windows remembers it off'
    Assert-Equal 0 ($sim::Scales[1]) 'the previous scale is back'
    Assert-Equal $false (Test-Path -LiteralPath (Join-Path $stateDirectory 'state.json')) 'no state is left'
    Assert-Equal 0 (Disconnect) 'a second undo has nothing to do'
    Assert-Equal $acerOnly (Get-Now) 'and leaves the displays alone'

    Assert-Equal 0 (Connect 3440 1440 120) 'an ultrawide client connects'
    Assert-Equal "$dummy 2560x1440 (0,0); $acer 2560x1440 (-2560,0)" (Get-Now) 'in the closest mode'
    Assert-Equal 2 ($sim::Scales[1]) 'scaling follows the mode it got (150%)'
    Assert-Equal $true (Test-Log 'does not offer 3440x1440@120; set it to the closest mode it has: 2560x1440@60. For an exact fit, add 3440x1440@120 to this display as a custom resolution') 'and the log says so, and names the resolution to add'
    Assert-Equal 0 (Disconnect @{}) 'undo without parameters succeeds, as after triple-Esc'
    Assert-Equal $acerOnly (Get-Now) 'and turns the dummy plug off too'

    Reset-Pc $acerOn $acer, $dummy
    $sim::RejectedModes.Add('2560x1440@60')
    Assert-Equal 0 (Connect 2560 1440 60) 'a rejected mode does not fail the session'
    Assert-Equal "$dummy 2560x1600 (0,0); $acer 2560x1440 (-2560,0)" (Get-Now) 'the next closest is used'
    [void](Disconnect)
    $sim::RejectedModes.Clear()
    $sim::RejectedModes.Add('1920x1080@120')
    Assert-Equal 0 (Connect 1920 1080 120) 'a rejected refresh rate does not fail the session either'
    Assert-Equal "$dummy 1920x1080 (0,0); $acer 2560x1440 (-2560,0)" (Get-Now) 'the resolution is kept'
    Assert-Equal $true (Test-Log 'set it to the closest mode it has: 1920x1080@100') 'at the next best rate'
    Assert-Equal $false (Test-Log 'custom resolution') 'without a hint to add a resolution, as the display has it'
    [void](Disconnect)
    Reset-Pc $acerOn $acer, $dummy
    $sim::Modes[$dummy] = $dummyModes + '2360x1640@60'
    Assert-Equal 0 (Connect 2360 1640 60) 'a resolution added to the dummy plug: connect succeeds'
    Assert-Equal "$dummy 2360x1640 (0,0); $acer 2560x1440 (-2560,0)" (Get-Now) 'and uses it'
    Assert-Equal $false (Test-Log 'custom resolution') 'without a hint'
    [void](Disconnect)
    Reset-Pc $acerOn $acer, $dummy
    $dummyModes | ForEach-Object { $sim::RejectedModes.Add($_) }
    Assert-Equal 0 (Connect 2560 1440 60) 'nor does a display that rejects every mode'
    [void](Disconnect)
    Assert-Equal $acerOnly (Get-Now) 'which is off afterwards'

    # --- The real monitors
    Reset-Pc $acerOn, $dellOn $acer, $dell, $dummy
    [void](Connect)
    Assert-Equal "$dummy 1920x1080 (0,0); $dell 1920x1080 (-4480,0); $acer 2560x1440 (-2560,0)" (Get-Now) 'keep all: both monitors stay on'
    [void](Disconnect)
    Assert-Equal "$dell 1920x1080 (-1920,0); $acerOnly" (Get-Now) 'keep all: undo'
    [void](Connect -With @{ StreamDisplay = 'IDVED11'; DisablePhysicalDisplays = $true })
    Assert-Equal "$dummy 1920x1080 (0,0)" (Get-Now) 'disable all: only the dummy plug is on'
    [void](Disconnect)
    Assert-Equal "$dell 1920x1080 (-1920,0); $acerOnly" (Get-Now) 'disable all: undo turns the monitors on and the dummy plug off'
    [void](Connect 640 480 60 -With @{ StreamDisplay = 'IDVED11'; KeepOnePhysicalDisplay = $true })
    Assert-Equal "$dummy 640x480 (0,0); $dell 1920x1080 (-1920,0)" (Get-Now) 'keep one: the least demanding monitor stays on, not the dummy plug'
    [void](Disconnect)
    [void](Connect -With @{ StreamDisplay = 'IDVED11'; PhysicalDisplayToKeep = 'ACR06C1' })
    Assert-Equal "$dummy 1920x1080 (0,0); $acer 2560x1440 (-2560,0)" (Get-Now) 'keep one: the named monitor stays on'
    [void](Disconnect)
    [void](Connect 640 480 60 -With @{ StreamDisplay = 'IDVED11'; PhysicalDisplayToKeep = 'IDVED11' })
    Assert-Equal "$dummy 640x480 (0,0); $dell 1920x1080 (-1920,0)" (Get-Now) 'keep one: the dummy plug cannot be the monitor to keep'
    Assert-Equal 0 (Disconnect) 'keep one: undo succeeds'
    Assert-Equal "$dell 1920x1080 (-1920,0); $acerOnly" (Get-Now) 'keep one: undo'

    # --- The dummy plug was on before the stream
    Reset-Pc $acerOn, "$dummy 0 2560 1440 0 0" $acer, $dummy
    Assert-Equal 0 (Connect) 'a dummy plug that duplicates the monitor: connect succeeds'
    Assert-Equal "$dummy 1920x1080 (0,0); $acer 2560x1440 (-2560,0)" (Get-Now) 'and gets its own part of the desktop'
    [void](Disconnect)
    Assert-Equal $acerOnly (Get-Now) 'and is off afterwards'
    Reset-Pc "$dummy 1 1920 1080 0 0", "$acer 0 2560 1440 1920 0" $acer, $dummy
    [void](Connect)
    Assert-Equal 0 (Disconnect) 'a dummy plug that was primary: undo succeeds'
    Assert-Equal $acerOnly (Get-Now) 'and the monitor is primary'
    Reset-Pc $acerOn, $dummyOn $acer, $dummy
    Assert-Equal 0 (Disconnect) 'undo without a session succeeds'
    Assert-Equal $acerOnly (Get-Now) 'and turns the dummy plug off'

    # --- Failures
    Reset-Pc $acerOn $acer
    Assert-Equal 1 (Connect) 'connect fails when the dummy plug is not connected'
    Assert-Equal $acerOnly (Get-Now) 'and changes nothing'
    Assert-Equal $true (Test-Log "No connected monitor matches -StreamDisplay 'IDVED11'") 'and the log says why'
    Reset-Pc $acerOn $acer, $dummy
    $sim::RefuseLayouts = 1
    Assert-Equal 0 (Connect) 'if Windows refuses the layout, extending the desktop turns the dummy plug on'
    [void](Disconnect)
    Assert-Equal $acerOnly (Get-Now) 'and undo turns it off'
    # Extending gives three displays, but no layout with all three is accepted to make one primary.
    Reset-Pc $acerOn, $dellOn $acer, $dell, $dummy
    $sim::FailAbovePaths = 2
    Assert-Equal 1 (Connect) 'connect fails when the dummy plug cannot be made primary'
    Assert-Equal "$dell 1920x1080 (-1920,0); $acerOnly" (Get-Now) 'and puts the monitors back with the dummy plug off'
    Assert-Equal $false (Test-Path -LiteralPath (Join-Path $stateDirectory 'state.json')) 'and leaves no state'

    Reset-Pc $acerOn $acer, $dummy
    [void](Connect)
    $sim::RefuseLayouts = 1
    Assert-Equal 0 (Disconnect) 'if Windows refuses the saved layout, its remembered one is used'
    Assert-Equal $acerOnly (Get-Now) 'without the dummy plug'
    [void](Connect -With @{ StreamDisplay = 'IDVED11'; DisablePhysicalDisplays = $true })
    $sim::RefuseLayouts = 1
    $sim::Database = $null
    Assert-Equal 0 (Disconnect) 'if Windows remembers no layout either, the desktop is extended'
    Assert-Equal "$acer 1920x1080 (0,0)" (Get-Now) 'and the dummy plug turned off'

    Reset-Pc "$dummy 1 1920 1080 0 0" $dummy
    Assert-Equal 0 (Set-Stream @{ Off = $true; Name = 'IDVED11' }) 'without another monitor, turning it off is not an error'
    Assert-Equal 0 (Connect) 'without another monitor, connect succeeds'
    Assert-Equal 0 (Disconnect) 'without another monitor, undo succeeds'
    Assert-Equal "$dummy 1920x1080 (0,0)" (Get-Now) 'without another monitor, the dummy plug stays on'

    Reset-Pc $acerOn $acer, $dummy
    [void](Connect -With @{ StreamDisplay = 'IDVED11'; DisablePhysicalDisplays = $true })
    Remove-Item -LiteralPath (Join-Path $stateDirectory 'state.json')
    Assert-Equal 0 (Disconnect) 'undo succeeds when the saved state is lost'
    Assert-Equal $acerOnly (Get-Now) 'and brings the monitor back without the dummy plug'
    [void](Connect -With @{ StreamDisplay = 'IDVED11'; DisablePhysicalDisplays = $true })
    $sim::DevicePaths[$dummy] = '\\?\DISPLAY#IDVED11#5&1a2b3c&0&UID9999#{e6f07b5f-ee97-4a90-b076-33f57bf4eaa7}'
    Assert-Equal 0 (Disconnect) 'undo succeeds when the dummy plug moved to another port'
    Assert-Equal $acerOnly (Get-Now) 'and turns it off there'
    $sim::RefuseLayouts = 99
    $sim::Current = $sim::Layout(@($acerOn, $dummyOn))
    Assert-Equal 1 (Set-Stream @{ Off = $true; Name = 'IDVED11' }) 'a dummy plug that cannot be turned off is reported'

    # --- Virtual Display Driver
    Reset-Pc $acerOn, $dummyOn $acer, $dummy
    $global:driver = 'Error'
    Assert-Equal 0 (Connect 2560 1600 60 -With @{}) 'without the option, the virtual display is used'
    Assert-Equal "MTT1337 2560x1600 (0,0)" (((Get-Now) -split '; ')[1]) 'without the option, it is primary in the client mode'
    Assert-Equal 0 (Disconnect @{}) 'without the option, undo succeeds'
    Assert-Equal "$dummy 1920x1080 (2560,0); $acerOnly" (Get-Now) 'without the option, undo turns every connected monitor on, as before'

    # A session whose undo never ran, followed by one with the other kind of display.
    Reset-Pc $acerOn $acer, $dummy
    $global:driver = 'Error'
    [void](Connect 2560 1600 60 -With @{ DisablePhysicalDisplays = $true })
    [void](Connect)
    Assert-Equal 0 (Disconnect) 'virtual display session left over: undo succeeds'
    Assert-Equal $acerOnly (Get-Now) 'virtual display session left over: both streamed displays are off'
    Assert-Equal 'Error' $global:driver 'virtual display session left over: the driver is disabled'
    [void](Connect)
    [void](Connect 2560 1600 60 -With @{})
    Assert-Equal 0 (Disconnect @{}) 'dummy plug session left over: undo succeeds'
    Assert-Equal 'Error' $global:driver 'dummy plug session left over: the driver is disabled'
    Assert-Equal "$dummy 1920x1080 (2560,0); $acerOnly" (Get-Now) 'dummy plug session left over: it is an ordinary monitor again'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
if ($script:failed) { Write-Host "$($script:failed) failed"; exit 1 }
Write-Host 'All passed'
