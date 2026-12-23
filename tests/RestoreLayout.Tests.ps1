# Tests which monitors Restore-VddSavedLayout and Restore-VddDisplayDatabase turn on, against simulated
# displays (see SimulatedDisplays.ps1). Changes no display settings and needs no administrator rights:
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\RestoreLayout.Tests.ps1
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'SimulatedDisplays.ps1')
Import-Module $module -Force -DisableNameChecking

$script:failed = 0
function Assert-Equal($Expected, $Actual, [string]$What) {
    if ($Expected -ceq $Actual) { Write-Host "ok   $What" } else {
        $script:failed++
        Write-Host "FAIL $What`n  expected: $Expected`n  actual:   $Actual" -ForegroundColor Red
    }
}

$acer = 'Acer 0 2560 1440 0 0'
$dell = 'Dell 1 1920 1080 -1920 0'
[SunshineVdd.Native]::Monitors = @('Acer', 'Dell', 'TV', 'MTT1337')
$stateDirectory = Join-Path ([IO.Path]::GetTempPath()) ('vdd-restore-' + [guid]::NewGuid().ToString('N'))

# Saves $Before with $ConnectedBefore as connect does (through the state file), then restores with
# $During on the desktop and $ConnectedAfter connected. Returns the resulting layout.
function Test-Restore {
    param([string[]]$Before, [string[]]$ConnectedBefore, [string[]]$During, [string[]]$ConnectedAfter,
        [string[]]$Remembered, [int]$FailAbovePaths = 99, [switch]$NewMonitorTakesPrimary)
    $sim = [SunshineVdd.Native]
    $sim::FailAbovePaths = $FailAbovePaths
    $sim::NewMonitorTakesPrimary = [bool]$NewMonitorTakesPrimary
    $sim::Connected = [Collections.Generic.List[string]]$ConnectedBefore
    $snapshot = $sim::Layout($Before)
    $sim::Current = $snapshot
    $state = [ordered]@{
        Layout        = (ConvertTo-VddSnapshotRecord $snapshot)
        LayoutTargets = @(Get-VddSnapshotTargets -Snapshot $snapshot)
    }
    Write-VddState -StateDirectory $stateDirectory -State ([pscustomobject]$state)

    $sim::Connected = [Collections.Generic.List[string]]$ConnectedAfter
    $sim::Current = $sim::Layout($During)
    $sim::Database = $null
    if ($Remembered) { $sim::Database = $sim::Layout($Remembered) }
    $ok = Restore-VddSavedLayout -State (Read-VddState -StateDirectory $stateDirectory) -MonitorIdPattern 'MTT1337' -DropVirtual
    if ($ok -ne $true) { return "not restored: $ok" }
    return $sim::Describe($sim::Current)
}

# Applies the layout Windows remembers with $Connected connected. Returns the resulting layout.
function Test-DatabaseRestore {
    param([string[]]$Connected, [string[]]$Remembered, [int]$FailAbovePaths = 99)
    $sim = [SunshineVdd.Native]
    $sim::FailAbovePaths = $FailAbovePaths
    $sim::NewMonitorTakesPrimary = $false
    $sim::Connected = [Collections.Generic.List[string]]$Connected
    $sim::Database = $sim::Layout($Remembered)
    $sim::Current = $sim::Layout(@('MTT1337 2 1280 720 0 0'))
    $ok = Restore-VddDisplayDatabase -MonitorIdPattern 'MTT1337'
    if ($ok -ne $true) { return "not restored: $ok" }
    return $sim::Describe($sim::Current)
}

try {
    $both = 'Acer 2560x1440 (0,0); Dell 1920x1080 (-1920,0)'
    $acerOnly = 'Acer 2560x1440 (0,0)'

    Assert-Equal $both (Test-Restore -Before $acer, $dell -ConnectedBefore Acer, Dell -During 'Acer 0 2560 1440 0 0' -ConnectedAfter Acer, Dell) `
        'both monitors on at connect: both come back'
    Assert-Equal $both (Test-Restore -Before $acer -ConnectedBefore Acer -During 'Dell 0 1920 1080 0 0' -ConnectedAfter Acer, Dell -Remembered $acer, $dell) `
        'a monitor connected mid-stream is on, where Windows remembers it'
    Assert-Equal $both ([SunshineVdd.Native]::Describe([SunshineVdd.Native]::Database)) `
        'Windows remembers the layout with that monitor on'
    Assert-Equal 'Acer 2560x1440 (0,0); Dell 1920x1080 (2560,0)' (Test-Restore -Before $acer -ConnectedBefore Acer -During 'Dell 0 1920 1080 0 0' -ConnectedAfter Acer, Dell -Remembered $acer) `
        'a monitor connected mid-stream is on even if Windows remembers it off'
    Assert-Equal 'Acer 2560x1440 (0,0); Dell 1920x1080 (2560,0)' (Test-Restore -Before $acer -ConnectedBefore Acer -During $acer -ConnectedAfter Acer, Dell -Remembered 'Dell 0 1920 1080 0 0', 'Acer 1 2560 1440 1920 0') `
        'a remembered layout with another primary display is not used'
    Assert-Equal $both (Test-Restore -Before $acer -ConnectedBefore Acer, Dell -During 'Dell 0 1920 1080 0 0' -ConnectedAfter Acer, Dell -Remembered $acer, $dell) `
        'a monitor that was connected but off before the stream is on'
    Assert-Equal "$both; TV 1920x1080 (2560,0)" (Test-Restore -Before $acer, $dell -ConnectedBefore Acer, Dell, TV -During $acer -ConnectedAfter Acer, Dell, TV -Remembered $acer, $dell) `
        'a monitor switched off on purpose is on next to the saved ones, which keep their place'
    [SunshineVdd.Native]::Monitors = @('Acer', 'Dell', 'ATV', 'MTT1337')
    Assert-Equal "ATV 1920x1080 (2560,0); $both" (Test-Restore -Before $acer -ConnectedBefore Acer -During $acer -ConnectedAfter Acer, ATV, Dell -Remembered $acer, $dell) `
        'a monitor Windows does not remember does not displace a remembered one that sorts after it'
    [SunshineVdd.Native]::Monitors = @('Acer', 'Dell', 'TV', 'MTT1337')
    Assert-Equal $acerOnly (Test-Restore -Before $acer -ConnectedBefore Acer -During $acer -ConnectedAfter Acer, MTT1337) `
        'the virtual display is not turned on'
    Assert-Equal $acerOnly (Test-Restore -Before $acer -ConnectedBefore Acer -During $acer -ConnectedAfter Acer, Dell -FailAbovePaths 1) `
        'the saved layout is still restored if the new monitor cannot be added'
    Assert-Equal $acerOnly (Test-Restore -Before $acer -ConnectedBefore Acer -During $acer -ConnectedAfter Acer, Dell -NewMonitorTakesPrimary) `
        'the saved layout is still restored if the new monitor takes over as primary'

    $dellRight = 'Acer 2560x1440 (0,0); Dell 1920x1080 (2560,0)'
    Assert-Equal $both (Test-DatabaseRestore -Connected Acer, Dell -Remembered $acer, $dell) `
        'Windows layout: remembered monitors keep their place'
    Assert-Equal $dellRight (Test-DatabaseRestore -Connected Acer, Dell -Remembered $acer) `
        'Windows layout: a monitor Windows remembers as off is on'
    Assert-Equal $dellRight ([SunshineVdd.Native]::Describe([SunshineVdd.Native]::Database)) `
        'Windows layout: Windows remembers that monitor on afterwards'
    Assert-Equal $acerOnly (Test-DatabaseRestore -Connected Acer, MTT1337 -Remembered $acer) `
        'Windows layout: the virtual display is not turned on'
    Assert-Equal $acerOnly (Test-DatabaseRestore -Connected Acer, Dell -Remembered $acer -FailAbovePaths 1) `
        'Windows layout: still applied if the other monitor cannot be added'
} finally {
    Remove-Item -LiteralPath $stateDirectory -Recurse -Force -ErrorAction SilentlyContinue
}
if ($script:failed) { Write-Host "$($script:failed) failed"; exit 1 }
Write-Host 'All passed'
