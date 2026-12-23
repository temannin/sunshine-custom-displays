<#
.SYNOPSIS
    Sunshine "undo" prep command: turn the virtual display off and restore the saved display layout.

.DESCRIPTION
    First stops the triple-Esc recovery listener (Connect-VirtualDisplay.ps1 -DisablePhysicalDisplays),
    if one is running. If the restore then fails, it starts the listener again, so the person at the
    PC can retry with Esc.
    1. Restores the virtual display's previous Windows scale.
    2. Disables the Virtual Display Driver device so the virtual monitor is removed, even if the
       device was enabled before the stream (pass -KeepDriverEnabled to leave it on).
    3. Applies the display layout saved when the stream started to the physical monitors. Saved
       paths are matched to the connected monitors by device path, because adapter IDs change
       when the driver restarts or the PC reboots. Every other connected physical
       monitor is turned on too, including one that was switched off before the stream.
    4. If that fails, asks Windows to apply the layout it remembers for the connected displays,
       and turns on any connected physical monitor that layout leaves off.
    5. Checks that no virtual display is left on the desktop, that the saved primary display is
       primary again, and that every monitor the connect script turned off
       (-DisablePhysicalDisplays, -KeepOnePhysicalDisplay) and that is still connected is back on.
       A monitor that is not in the saved layout and is still off is only logged, not a failure.
    6. Undoes the mods that ran on connect (see mods.json), whether or not the restore worked.
    Any failure exits with code 1 and keeps the saved state for a retry.

    After a stream of a physical display (Connect-VirtualDisplay.ps1 -StreamDisplay), step 2 is
    skipped, and steps 3 to 5 leave that display off instead of turning it on. If no other monitor is
    connected it stays on, because Windows needs one. Without saved state, -StreamDisplay still turns
    that display off if it is on.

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
    # The physical display that is streamed instead of a virtual one and has to be off when no stream
    # is running; same value as for Connect-VirtualDisplay.ps1. Default: the one in the saved state.
    [string]$StreamDisplay,
    # How long to wait for the virtual display to leave the desktop after disabling the driver.
    [int]$DisplayWaitSeconds = 10,
    # How long to keep retrying when Windows denies access to the display configuration
    # (ERROR_ACCESS_DENIED, e.g. while the lock screen or a UAC prompt is showing).
    [int]$DesktopAccessWaitSeconds = 30,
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

# Disables the driver's device and waits for the virtual display to leave the desktop. Returns an
# error message, or $null when the virtual display is gone.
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
    Write-VddLog "Could not remove the virtual display: $problem" 'ERROR'
    return $problem
}

$stoppedListener = $null
Write-VddLog '===== Disconnect-VirtualDisplay start ====='
Write-VddLog ("User={0}\{1} Admin={2} PS={3}" -f $env:USERDOMAIN, $env:USERNAME, (Test-VddAdmin), $PSVersionTable.PSVersion)
try { Write-VddSunshineEnvironment } catch { Write-VddLog "Could not log the Sunshine environment: $($_.Exception.Message)" 'WARN' }
try { Write-VddDesktopAccess } catch { Write-VddLog "Could not check desktop access: $($_.Exception.Message)" 'WARN' }

try {
    if (-not (Test-VddAdmin)) {
        throw 'Administrator rights are required (enable "elevated" on the Sunshine prep command)'
    }
    # Stop the triple-Esc listener first, so it can't start a second restore while this one runs.
    try { $stoppedListener = Stop-VddEscapeListener -StateDirectory $StateDirectory } catch { Write-VddLog "Could not stop the triple-Esc listener: $($_.Exception.Message)" 'WARN' }
    Write-VddDisplayList 'Displays before restore:'

    $state = Read-VddState -StateDirectory $StateDirectory
    $streamTarget = ''
    if ($state -and $state.PSObject.Properties['StreamDisplay'] -and $state.StreamDisplay) {
        if (-not $StreamDisplay) { $StreamDisplay = [string]$state.StreamDisplay }
        # The monitor that was streamed, in case the name matches more than one now.
        if ($StreamDisplay -eq $state.StreamDisplay -and (Get-VddConnectedTargets).ContainsKey([string]$state.StreamTarget)) { $streamTarget = [string]$state.StreamTarget }
    }
    if ($StreamDisplay) {
        if (-not $streamTarget) { $streamTarget = Resolve-VddStreamDisplay -Name $StreamDisplay -MonitorIdPattern $MonitorIdPattern }
        if ($streamTarget) {
            Write-VddLog "Stream display '$StreamDisplay', to be left off: $streamTarget"
        } else {
            Write-VddLog "Stream display '$StreamDisplay' is not connected" 'WARN'
        }
    }
    if (-not $state) {
        Write-VddLog "No saved state in $StateDirectory; nothing to restore" 'WARN'
        if ($DisableDriver) {
            $device = Get-VddDevice -HardwareIds $DeviceHardwareId -FriendlyNames $DeviceFriendlyName
            $problem = Remove-VirtualDisplay -InstanceId $device.InstanceId
            $applied = Restore-VddDisplayDatabase -MonitorIdPattern $MonitorIdPattern -StreamTarget $streamTarget -AccessWaitSeconds $DesktopAccessWaitSeconds
            Write-VddDisplayList 'Displays after restore:'
            if ($problem) { throw "Could not remove the virtual display: $problem" }
            if (-not $applied) { throw "Could not apply Windows' remembered display layout" }
        } elseif (Test-VddStreamDisplayLeftOn -StreamTarget $streamTarget -MonitorIdPattern $MonitorIdPattern) {
            Write-VddLog "The stream display is on; applying Windows' remembered layout without it"
            [void](Restore-VddDisplayDatabase -MonitorIdPattern $MonitorIdPattern -StreamTarget $streamTarget -AccessWaitSeconds $DesktopAccessWaitSeconds)
            $off = Disable-VddStreamDisplay -StreamTarget $streamTarget -MonitorIdPattern $MonitorIdPattern -AccessWaitSeconds $DesktopAccessWaitSeconds
            Write-VddDisplayList 'Displays after restore:'
            if (-not $off) { throw 'Could not turn the stream display off' }
        } elseif (@(Get-VddAttachedVirtualDisplays $AdapterName $MonitorIdPattern).Count -gt 0) {
            Write-VddLog 'A virtual display is on the desktop, but without saved state it is left alone; run with -DisableDriver to remove it' 'WARN'
        }
        Invoke-VddMods -Phase Disconnect -ScriptDirectory $scriptDir -StateDirectory $StateDirectory
        Write-VddLog '===== Disconnect-VirtualDisplay done ====='
        exit 0
    }
    Write-VddLog "Saved state from $($state.CreatedAt); device $($state.DeviceInstanceId) was enabled before: $($state.DeviceWasEnabled)"
    $savedTargets = @()
    if ($state.PSObject.Properties['LayoutTargets'] -and $state.LayoutTargets) { $savedTargets = @($state.LayoutTargets | ForEach-Object { [string]$_ }) }
    # Work out the saved primary monitor now: for older state files this needs the saved adapters,
    # which may disappear once the driver is disabled.
    $savedPrimary = Get-VddSnapshotPrimaryTarget -Snapshot (ConvertFrom-VddSnapshotRecord $state.Layout) -Targets $savedTargets
    if ($streamTarget -and $savedPrimary -eq $streamTarget) {
        Write-VddLog 'The stream display was primary before the stream; another display takes over'
        $savedPrimary = ''
    } elseif ($savedPrimary) { Write-VddLog "Saved primary display: $savedPrimary" } else { Write-VddLog 'Saved primary display: unknown' 'WARN' }

    # Step 1: put the virtual display's scale back while it is still active. Best effort: the API
    # is undocumented, so a failure is logged and the rest of the restore continues.
    if ($state.PSObject.Properties['Scale'] -and $state.Scale -and $state.Scale.Previous) {
        try {
            $scaled = [string]$state.Scale.DeviceName
            if ($streamTarget) {
                # Windows may have renamed the display since, for example after a restart.
                $own = Get-VddOwnDisplay -Target $streamTarget
                if (-not $own) { throw 'the stream display is already off' }
                $scaled = $own.DeviceName
            }
            Write-VddLog "Step 1: restoring $scaled scale to $($state.Scale.Previous)%"
            [void](Set-VddDpiScale -GdiName $scaled -Percent ([int]$state.Scale.Previous))
        } catch {
            Write-VddLog "Could not restore display scaling: $($_.Exception.Message)" 'WARN'
        }
    } else {
        Write-VddLog 'Step 1: no saved scale to restore'
    }

    # Step 2: turn the virtual display off first. Disabling the device does not need access to the
    # desktop, removes the virtual monitor even if the layout calls below fail, and leaves only
    # the physical monitors for the saved layout. This happens even if the device was enabled
    # before the stream: the Virtual Display Driver starts out enabled after installation.
    $removeError = $null
    # No device is recorded when a physical display was streamed: then there is no virtual display to
    # remove, and one that is on belongs to the saved layout.
    $usedDriver = [bool]$state.DeviceInstanceId
    if (-not $usedDriver) {
        $KeepDriverEnabled = $true
        Write-VddLog 'Step 2: not needed, the stream did not use the virtual display'
    } elseif ($KeepDriverEnabled) {
        Write-VddLog 'Step 2: leaving the driver device enabled (-KeepDriverEnabled)'
    } else {
        if ($state.DeviceWasEnabled) {
            Write-VddLog 'Step 2: disabling the driver device to remove the virtual display (it was enabled before the stream; pass -KeepDriverEnabled to leave it on)'
        } else {
            Write-VddLog 'Step 2: disabling the driver device to remove the virtual display'
        }
        $removeError = Remove-VirtualDisplay -InstanceId $state.DeviceInstanceId
    }

    # Step 3: apply the saved layout to the monitors that are connected now.
    Write-VddLog 'Step 3: restoring the saved display layout'
    $restored = $false
    try {
        $restored = Restore-VddSavedLayout -State $state -MonitorIdPattern $MonitorIdPattern -StreamTarget $streamTarget -DropVirtual:(-not $KeepDriverEnabled) -AccessWaitSeconds $DesktopAccessWaitSeconds
    } catch {
        Write-VddLog "Layout restore failed: $($_.Exception.Message)" 'WARN'
    }

    # Step 4: if that failed, use Windows' remembered layout for the connected displays. With the
    # virtual display gone, that is the normal desktop.
    $databaseApplied = $false
    if ($restored) {
        Write-VddLog 'Step 4: not needed'
    } else {
        Write-VddLog 'Step 4: applying the Windows display database layout instead'
        $databaseApplied = Restore-VddDisplayDatabase -MonitorIdPattern $MonitorIdPattern -StreamTarget $streamTarget -AccessWaitSeconds $DesktopAccessWaitSeconds
    }

    # Last resort if the driver could not be disabled: take the virtual display off the desktop.
    if (-not $KeepDriverEnabled -and @(Get-VddAttachedVirtualDisplays $AdapterName $MonitorIdPattern).Count -gt 0) {
        try {
            $n = Disable-VddVirtualDisplayPaths $AdapterName $MonitorIdPattern
            Write-VddLog "Deactivated $n virtual display path(s)"
        } catch {
            Write-VddLog "Deactivating the virtual display paths failed: $($_.Exception.Message)" 'ERROR'
        }
    }

    # Neither layout should have left the stream display on, but make sure.
    $streamOff = $true
    if ($streamTarget) {
        try {
            $streamOff = Disable-VddStreamDisplay -StreamTarget $streamTarget -MonitorIdPattern $MonitorIdPattern
        } catch {
            $streamOff = $false
            Write-VddLog "Turning the stream display off failed: $($_.Exception.Message)" 'ERROR'
        }
    }

    # Step 5: check the result. Any problem means a failed restore: exit 1 and keep the state.
    Start-Sleep -Milliseconds 500
    Write-VddDisplayList 'Displays after restore:'
    $failures = @()
    if (-not $streamOff) { $failures += "the stream display $streamTarget is still on" }
    if ($removeError) { $failures += "the virtual display could not be removed ($removeError)" }
    if (-not $restored -and -not $databaseApplied) { $failures += "neither the saved layout nor Windows' remembered layout could be applied" }
    $attached = @(Get-VddDisplays | Where-Object { $_.Attached })
    $primary = @($attached | Where-Object { $_.Primary })
    if (-not $KeepDriverEnabled) {
        $left = @(Get-VddAttachedVirtualDisplays $AdapterName $MonitorIdPattern)
        if ($left.Count -gt 0) { $failures += "virtual display $($left[0].DeviceName) is still on the desktop" }
    }
    if ($primary.Count -eq 0) {
        $failures += 'no display is primary'
    } elseif (-not $KeepDriverEnabled -and (Test-VddIsVirtualDisplay $primary[0] $AdapterName $MonitorIdPattern)) {
        $failures += "the virtual display $($primary[0].DeviceName) is still primary"
    }
    if ($savedPrimary) {
        $connected = Get-VddConnectedTargets
        $currentPrimary = Get-VddPrimaryTarget
        if ($connected.ContainsKey($savedPrimary) -and $currentPrimary -ne $savedPrimary) {
            $failures += "the primary display is '$currentPrimary', expected '$savedPrimary'"
        }
    }
    # Not a failure if one is still off: the saved layout is back, and a retry would not go better.
    $unsaved = @()
    if ($savedTargets.Count -gt 0) { $unsaved = @(Get-VddUnsavedTargets -SavedTargets $savedTargets -MonitorIdPattern $MonitorIdPattern -StreamTarget $streamTarget) }
    if ($unsaved.Count -gt 0) {
        $activeNow = @(Get-VddSnapshotTargets -Snapshot ([SunshineVdd.Ccd]::Query($true)))
        foreach ($t in $unsaved) {
            if ($activeNow -contains $t) {
                Write-VddLog "Monitor that was not in the saved layout is on: $t"
            } else {
                Write-VddLog "Monitor that was not in the saved layout is off; turn it on in Settings > System > Display: $t" 'WARN'
            }
        }
    }
    if ($state.PSObject.Properties['DeactivatedTargets'] -and $state.DeactivatedTargets) {
        $connected = Get-VddConnectedTargets
        $activeNow = @(Get-VddSnapshotTargets -Snapshot ([SunshineVdd.Ccd]::Query($true)))
        foreach ($t in @($state.DeactivatedTargets | ForEach-Object { [string]$_ })) {
            if ($MonitorIdPattern -and $t -like "*$MonitorIdPattern*") { continue }
            if ($streamTarget -and $t -eq $streamTarget) { continue }
            if ($unsaved -contains $t) { continue }
            if ($savedTargets.Count -gt 0 -and $savedTargets -notcontains $t) {
                Write-VddLog "Monitor turned off for the stream is not in the saved layout; not checking it: $t" 'WARN'
            } elseif (-not $connected.ContainsKey($t)) {
                Write-VddLog "Monitor turned off for the stream is no longer connected: $t" 'WARN'
            } elseif ($activeNow -notcontains $t) {
                $failures += "monitor $($connected[$t].Name) ($t), turned off for the stream, is still off"
            } else {
                Write-VddLog "Monitor turned off for the stream is back on: $($connected[$t].Name)"
            }
        }
    }
    Write-VddLog ("Step 5: saved layout restored: {0}; Windows layout applied: {1}; problems: {2}" -f $restored, $databaseApplied, $failures.Count)
    if ($failures.Count -gt 0) { throw ('Restore incomplete: ' + ($failures -join '; ')) }

    Remove-VddState -StateDirectory $StateDirectory
    Invoke-VddMods -Phase Disconnect -ScriptDirectory $scriptDir -StateDirectory $StateDirectory
    Write-VddLog '===== Disconnect-VirtualDisplay done ====='
    exit 0
} catch {
    Write-VddLog "Restore failed: $($_.Exception.Message)" 'ERROR'
    if ($_.ScriptStackTrace) { Write-VddLog "Stack: $($_.ScriptStackTrace)" 'DEBUG' }
    # The physical displays may still be off: give the person at the PC the triple-Esc retry back.
    if ($stoppedListener) {
        try {
            if ($null -ne (Get-VddStateSessionId -StateDirectory $StateDirectory)) {
                [void](Start-VddEscapeListener -StateDirectory $StateDirectory -EncodedCommand ([string]$stoppedListener.Command))
                Write-VddLog 'Started the triple-Esc listener again: press Esc 3 times at the PC to retry the restore'
            }
        } catch {
            Write-VddLog "Could not start the triple-Esc listener again: $($_.Exception.Message)" 'WARN'
        }
    }
    Invoke-VddMods -Phase Disconnect -ScriptDirectory $scriptDir -StateDirectory $StateDirectory
    Write-VddLog '===== Disconnect-VirtualDisplay failed (state kept for a retry) ====='
    exit 1
}
