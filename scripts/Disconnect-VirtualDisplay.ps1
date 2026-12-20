<#
.SYNOPSIS
    Sunshine "undo" prep command: turn the virtual display off and restore the saved display layout.

.DESCRIPTION
    Restores the virtual display's previous Windows scale and the display layout saved when the
    stream started, then disables the Virtual Display Driver device so the virtual monitor is
    removed, even if the device was enabled before the stream (pass -KeepDriverEnabled to leave it
    on). It then checks that no virtual display is left on the desktop and that a physical display
    is primary. If the saved layout cannot be applied (for example after a reboot, when adapter IDs
    change), Windows is asked to apply the layout it remembers for the displays that are connected,
    which brings back the normal physical monitor setup.

    Sunshine runs this only when the app session ends (Quit in Moonlight, closing the app in the
    Sunshine web UI, starting a different app, or Sunshine stopping), not when a client merely
    disconnects. See README "Ending the session".

    Requires administrator rights (set "elevated": true on the Sunshine prep command).

.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File Disconnect-VirtualDisplay.ps1
#>
[CmdletBinding()]
param(
    # Leave the driver's device enabled after restoring the layout.
    [switch]$KeepDriverEnabled,
    # Disable the driver's device even when no saved state exists (recovery after a lost state file).
    [switch]$DisableDriver,
    [string[]]$DeviceHardwareId = @('Root\MttVDD'),
    [string[]]$DeviceFriendlyName = @('Virtual Display Driver', 'IddSampleDriver Device HDR'),
    # Adapter names reported by EnumDisplayDevices for the virtual display.
    [string[]]$AdapterName = @('Virtual Display Driver', 'IddSampleDriver Device HDR'),
    # Text in the virtual monitor's device ID (EDID manufacturer MTT, product 1337 by default).
    [string]$MonitorIdPattern = 'MTT1337',
    # How long to wait for the virtual display to leave the desktop after disabling the driver.
    [int]$DisplayWaitSeconds = 10,
    # Default: %ProgramData%\SunshineVirtualDisplay\state.
    [string]$StateDirectory,
    # Default: %ProgramData%\SunshineVirtualDisplay\logs\sunshine-vdd.log.
    [string]$LogPath
)

$ErrorActionPreference = 'Stop'

# Defaults that depend on paths are resolved here rather than in param(): Windows PowerShell 5.1
# leaves $PSScriptRoot empty while param() defaults are evaluated under -File, and an error there
# would stop the script before it could log anything.
$dataDir = $env:ProgramData
if (-not $dataDir) { $dataDir = [Environment]::GetFolderPath('CommonApplicationData') }
if (-not $LogPath) { $LogPath = Join-Path $dataDir 'SunshineVirtualDisplay\logs\sunshine-vdd.log' }
try {
    $scriptDir = $PSScriptRoot
    if (-not $scriptDir -and $MyInvocation.MyCommand.Path) { $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path }
    if (-not $scriptDir) { throw 'Could not determine the folder this script is in' }
    if (-not $StateDirectory) { $StateDirectory = Join-Path $dataDir 'SunshineVirtualDisplay\state' }
    Import-Module (Join-Path $scriptDir 'SunshineVdd.psm1') -Force -DisableNameChecking
    Initialize-VddLog -Path $LogPath
} catch {
    # The module (and Write-VddLog) may not be loaded, so write the failure to the log directly.
    $line = '{0} [ERROR] [pid {1}] Disconnect-VirtualDisplay could not start: {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'), $PID, $_
    try {
        $logDir = Split-Path -Parent $LogPath
        if ($logDir -and -not (Test-Path -LiteralPath $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
        Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8
    } catch { }
    Write-Host $line
    exit 1
}

# Disables the driver's device and waits for the virtual display to leave the desktop. If either
# fails, deactivates the virtual display's paths instead so it at least stops being part of the
# desktop. Returns an error message, or $null when the virtual display is gone.
function Remove-VirtualDisplay {
    param([string]$InstanceId)
    $problem = $null
    try {
        Write-VddLog "Driver device before disabling: $(Get-VddDeviceStatusText -InstanceId $InstanceId)"
        if (Test-VddDeviceEnabled -InstanceId $InstanceId) {
            Disable-VddDevice -InstanceId $InstanceId
        } else {
            Write-VddLog 'Driver device is already disabled'
        }
        Write-VddLog "Driver device after disabling: $(Get-VddDeviceStatusText -InstanceId $InstanceId)"
        if (Test-VddDeviceEnabled -InstanceId $InstanceId) { $problem = 'the driver device still reports status OK after disabling it' }
    } catch {
        $problem = "disabling the driver device failed: $($_.Exception.Message)"
    }

    if (Wait-VddVirtualDisplayGone $AdapterName $MonitorIdPattern -TimeoutSeconds $DisplayWaitSeconds) {
        Write-VddLog 'Virtual display is no longer on the desktop'
        if ($problem) { Write-VddLog "Driver device: $problem" 'WARN' }
        return $null
    }
    if (-not $problem) { $problem = "the virtual display was still on the desktop $DisplayWaitSeconds seconds after disabling the driver device" }
    Write-VddLog "Could not remove the virtual display: $problem; deactivating its display paths instead" 'ERROR'
    try {
        $n = Disable-VddVirtualDisplayPaths $AdapterName $MonitorIdPattern
        Write-VddLog "Deactivated $n virtual display path(s)"
    } catch {
        Write-VddLog "Deactivating the virtual display paths failed: $($_.Exception.Message)" 'ERROR'
    }
    return $problem
}

Write-VddLog '===== Disconnect-VirtualDisplay start ====='
Write-VddLog ("User={0}\{1} Admin={2} PS={3} SUNSHINE_APP_NAME={4} SUNSHINE_CLIENT_NAME={5}" -f
    $env:USERDOMAIN, $env:USERNAME, (Test-VddAdmin), $PSVersionTable.PSVersion, $env:SUNSHINE_APP_NAME, $env:SUNSHINE_CLIENT_NAME)

try {
    if (-not (Test-VddAdmin)) {
        throw 'Administrator rights are required (enable "elevated" on the Sunshine prep command)'
    }
    Write-VddDisplayList 'Displays before restore:'

    $state = Read-VddState -StateDirectory $StateDirectory
    if (-not $state) {
        Write-VddLog "No saved state in $StateDirectory; nothing to restore" 'WARN'
        if ($DisableDriver) {
            $device = Get-VddDevice -HardwareIds $DeviceHardwareId -FriendlyNames $DeviceFriendlyName
            $problem = Remove-VirtualDisplay -InstanceId $device.InstanceId
            [void](Restore-VddDisplayDatabase)
            Write-VddDisplayList 'Displays after restore:'
            if ($problem) { throw "Could not remove the virtual display: $problem" }
        } elseif (@(Get-VddAttachedVirtualDisplays $AdapterName $MonitorIdPattern).Count -gt 0) {
            Write-VddLog 'A virtual display is on the desktop, but without saved state it is left alone; run with -DisableDriver to remove it' 'WARN'
        }
        Write-VddLog '===== Disconnect-VirtualDisplay done ====='
        exit 0
    }
    Write-VddLog "Saved state from $($state.CreatedAt); device $($state.DeviceInstanceId) was enabled before: $($state.DeviceWasEnabled)"

    # Step 1: put the virtual display's scale back while it is still active. Best effort: the API
    # is undocumented, so a failure is logged and the rest of the restore continues.
    if ($state.PSObject.Properties['Scale'] -and $state.Scale -and $state.Scale.Previous) {
        try {
            Write-VddLog "Step 1: restoring $($state.Scale.DeviceName) scale to $($state.Scale.Previous)%"
            [void](Set-VddDpiScale -GdiName $state.Scale.DeviceName -Percent ([int]$state.Scale.Previous))
        } catch {
            Write-VddLog "Could not restore display scaling: $($_.Exception.Message)" 'WARN'
        }
    } else {
        Write-VddLog 'Step 1: no saved scale to restore'
    }

    # Step 2: put the saved layout back, which makes the physical display primary again.
    Write-VddLog 'Step 2: restoring the saved display layout'
    $restored = $false
    try {
        $restored = Restore-VddDisplayConfig -Snapshot (ConvertFrom-VddSnapshotRecord $state.Layout)
    } catch {
        Write-VddLog "Layout restore failed: $($_.Exception.Message)" 'WARN'
    }

    # Step 3: turn the virtual display off. This happens even if the device was enabled before the
    # stream: the Virtual Display Driver starts out enabled after installation, and leaving it on
    # keeps the virtual monitor on the desktop after the stream.
    $removeError = $null
    if ($KeepDriverEnabled) {
        Write-VddLog 'Step 3: leaving the driver device enabled (-KeepDriverEnabled)'
    } else {
        if ($state.DeviceWasEnabled) {
            Write-VddLog 'Step 3: disabling the driver device to remove the virtual display (it was enabled before the stream; pass -KeepDriverEnabled to leave it on)'
        } else {
            Write-VddLog 'Step 3: disabling the driver device to remove the virtual display'
        }
        $removeError = Remove-VirtualDisplay -InstanceId $state.DeviceInstanceId
    }

    # Step 4: make sure a physical display is primary. With the virtual display gone, Windows'
    # remembered layout for the remaining monitors is the normal desktop.
    $attached = @(Get-VddDisplays | Where-Object { $_.Attached })
    $primary = @($attached | Where-Object { $_.Primary })
    $primaryIsVirtual = ($primary.Count -gt 0) -and (Test-VddIsVirtualDisplay $primary[0] $AdapterName $MonitorIdPattern)
    if (-not $restored -or $primary.Count -eq 0 -or ($primaryIsVirtual -and -not $KeepDriverEnabled)) {
        Write-VddLog ("Step 4: applying the Windows display database layout (saved layout restored: {0}, attached displays: {1}, primary is virtual: {2})" -f
            $restored, $attached.Count, $primaryIsVirtual)
        [void](Restore-VddDisplayDatabase)
    } else {
        Write-VddLog "Step 4: $($primary[0].DeviceName) is the primary display"
    }

    Start-Sleep -Milliseconds 500
    Write-VddDisplayList 'Displays after restore:'
    if ($removeError) { throw "Display layout handled, but the virtual display could not be removed: $removeError" }
    if (-not $KeepDriverEnabled) {
        $left = @(Get-VddAttachedVirtualDisplays $AdapterName $MonitorIdPattern)
        if ($left.Count -gt 0) { throw "Verification failed: virtual display $($left[0].DeviceName) is still on the desktop" }
    }
    Remove-VddState -StateDirectory $StateDirectory
    Write-VddLog '===== Disconnect-VirtualDisplay done ====='
    exit 0
} catch {
    Write-VddLog "Restore failed: $($_.Exception.Message)" 'ERROR'
    if ($_.ScriptStackTrace) { Write-VddLog "Stack: $($_.ScriptStackTrace)" 'DEBUG' }
    Write-VddLog '===== Disconnect-VirtualDisplay failed (state kept for a retry) ====='
    exit 1
}
