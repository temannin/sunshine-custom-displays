<#
.SYNOPSIS
    Sunshine "do" prep command: switch to a Virtual Display Driver monitor that matches the client.

.DESCRIPTION
    Reads SUNSHINE_CLIENT_WIDTH, SUNSHINE_CLIENT_HEIGHT and SUNSHINE_CLIENT_FPS (set by Sunshine for
    prep commands), then:
      1. saves the current display layout and driver state to a state file,
      2. adds WIDTHxHEIGHT@FPS to the Virtual Display Driver's vdd_settings.xml if it is missing,
      3. enables the driver's device (restarting it when the settings file changed),
      4. sets the virtual display to the requested mode and makes it the primary display; without
         options, it also turns back on every physical display that was on before (Windows may
         apply a remembered layout with some of them off when the virtual display appears),
      5. optionally deactivates every other display (-DisablePhysicalDisplays), or every physical
         display but one (-KeepOnePhysicalDisplay),
      6. sets the virtual display's Windows scaling for the client resolution (see scaling.json),
      7. with -DisablePhysicalDisplays, starts the triple-Esc recovery listener
         (Watch-EscapeRecovery.ps1): pressing Esc three times quickly on a keyboard connected to the
         PC restores the physical displays if the stream fails or the undo command never runs,
      8. runs the mods turned on in mods.json (none by default).
    None of the stream-time layouts are saved to the Windows display database, so Windows never
    remembers a layout with a physical display turned off.
    If any step fails, the saved layout is restored and the driver is put back the way it was, so the
    physical display stays usable. A scaling failure is only logged; it never stops the stream.
    Disconnect-VirtualDisplay.ps1 undoes a successful run, including the previous scale.

    With -StreamDisplay, a physical display such as an HDMI dummy plug is streamed in place of the
    virtual one. Steps 2 and 3 are replaced by turning that display on, step 4 sets it to the client's
    mode or the closest one it offers, and Virtual Display Driver is not used. The other steps are the
    same, and the stream display never counts as one of the physical displays. Pass the same value to
    Disconnect-VirtualDisplay.ps1, which turns the display off again.

    Requires administrator rights (set "elevated": true on the Sunshine prep command).

.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File Connect-VirtualDisplay.ps1

.EXAMPLE
    # Manual test without Sunshine:
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File Connect-VirtualDisplay.ps1 -Width 2732 -Height 2048 -RefreshRate 120
#>
[CmdletBinding()]
param(
    # Overrides SUNSHINE_CLIENT_WIDTH.
    [int]$Width,
    # Overrides SUNSHINE_CLIENT_HEIGHT.
    [int]$Height,
    # Overrides SUNSHINE_CLIENT_FPS.
    [double]$RefreshRate,
    # Deactivate every display except the virtual one while streaming.
    [switch]$DisablePhysicalDisplays,
    # With -DisablePhysicalDisplays: don't start the triple-Esc recovery listener.
    [switch]$NoEscapeRecovery,
    # With -DisablePhysicalDisplays: three Esc presses within this many seconds (0.3 to 10) on a
    # keyboard connected to the PC restore the physical displays.
    [double]$EscapeWindowSeconds = 1.5,
    # With -DisablePhysicalDisplays: the listener also logs the first 50 key events of every kind,
    # not only Esc events.
    [switch]$EscapeRecoveryDebug,
    # Keep exactly one physical display on while streaming (the least demanding one: lowest
    # width x height x refresh rate) and deactivate the others. Cannot be combined with
    # -DisablePhysicalDisplays.
    [switch]$KeepOnePhysicalDisplay,
    # The physical display to keep (implies -KeepOnePhysicalDisplay): its monitor ID such as
    # DELA0A3, its monitor device path, its friendly name, or its \\.\DISPLAYn name; wildcards work.
    # Falls back to the least demanding display when no active display matches.
    [string]$PhysicalDisplayToKeep,
    # Stream this physical display (e.g. an HDMI dummy plug) instead of a virtual one, and keep it off
    # when no stream is running: its monitor ID such as IDVED11, its friendly name, or its monitor
    # device path; wildcards work. "Set-StreamDisplay.ps1 -List" shows the values.
    [string]$StreamDisplay,
    # Path to vdd_settings.xml. Default: HKLM\SOFTWARE\MikeTheTech\VirtualDisplayDriver\VDDPATH, else C:\VirtualDisplayDriver.
    [string]$VddSettingsPath,
    # Hardware IDs that identify the driver's device in Device Manager.
    [string[]]$DeviceHardwareId = @('Root\MttVDD'),
    # Device Manager names that identify the driver's device (current and older releases).
    [string[]]$DeviceFriendlyName = @('Virtual Display Driver', 'IddSampleDriver Device HDR'),
    # Adapter names reported by EnumDisplayDevices for the virtual display.
    [string[]]$AdapterName = @('Virtual Display Driver', 'IddSampleDriver Device HDR'),
    # Text in the virtual monitor's device ID (EDID manufacturer MTT, product 1337 by default).
    [string]$MonitorIdPattern = 'MTT1337',
    # How long to wait for the virtual display (or -StreamDisplay) to appear after turning it on.
    [int]$DisplayWaitSeconds = 20,
    # Default: %ProgramData%\SunshineVirtualDisplay\state.
    [string]$StateDirectory,
    # Default: %ProgramData%\SunshineVirtualDisplay\logs\sunshine-vdd.log.
    [string]$LogPath,
    # Exit 0 after a failed (rolled back) setup so Sunshine still streams the physical display.
    [switch]$ContinueOnError,
    # Scaling rules (JSON). Missing file = built-in rules. See README "Display scaling".
    # Default: scaling.json in the script's folder.
    [string]$ScalingConfigPath,
    # Force this scale percentage (e.g. 200) instead of the rules.
    [int]$Scale = 0,
    # Leave Windows scaling alone.
    [switch]$NoScaling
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
    if (-not $ScalingConfigPath) { $ScalingConfigPath = Join-Path $scriptDir 'scaling.json' }
    Import-Module (Join-Path $scriptDir 'SunshineVdd.psm1') -Force -DisableNameChecking
    Initialize-VddLog -Path $LogPath
} catch {
    # The module (and Write-VddLog) may not be loaded, so write the failure to the log directly.
    $line = '{0} [ERROR] [pid {1}] Connect-VirtualDisplay could not start: {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'), $PID, $_
    try {
        $logDir = Split-Path -Parent $LogPath
        if ($logDir -and -not (Test-Path -LiteralPath $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
        Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8
    } catch { }
    Write-Host $line
    # Nothing has been changed yet, so -ContinueOnError can let Sunshine stream the physical display.
    if ($ContinueOnError) { exit 0 }
    exit 1
}

function Read-ClientValue {
    param([string]$Name, $Explicit)
    if ($Explicit) { return $Explicit }
    $raw = [Environment]::GetEnvironmentVariable($Name)
    if ([string]::IsNullOrWhiteSpace($raw)) { throw "$Name is not set (is this running as a Sunshine prep command?)" }
    $value = 0.0
    if (-not [double]::TryParse($raw.Trim(), [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$value) -or $value -le 0) {
        throw "$Name has an invalid value: '$raw'"
    }
    return $value
}

function Wait-VirtualDisplay {
    param([int]$TimeoutSeconds)
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    $extendAt = (Get-Date).AddSeconds([math]::Max(3, [int]($TimeoutSeconds / 3)))
    $extendTried = $false
    while ($true) {
        $candidates = @(Get-VddDisplays | Where-Object { Test-VddIsVirtualDisplay $_ $AdapterName $MonitorIdPattern })
        $attached = @($candidates | Where-Object { $_.Attached })
        if ($attached.Count -gt 0) { return $attached[0] }
        $now = Get-Date
        if (-not $extendTried -and $now -ge $extendAt) {
            # Windows can remember the virtual monitor as "not part of the desktop"; extending
            # the desktop to every connected display attaches it.
            Write-VddLog 'Virtual display not attached to the desktop yet; applying extend topology'
            [void][SunshineVdd.Ccd]::ApplyTopology([SunshineVdd.Ccd]::SDC_APPLY -bor [SunshineVdd.Ccd]::SDC_TOPOLOGY_EXTEND)
            $extendTried = $true
        }
        if ($now -ge $deadline) {
            Write-VddDisplayList 'Displays at timeout:'
            throw "Virtual display did not appear on the desktop within $TimeoutSeconds seconds"
        }
        Start-Sleep -Milliseconds 500
    }
}

# Records the monitors this run deactivated in the state file, so the undo can check that each of
# them came back. Keeps those recorded by an earlier session whose undo did not run.
function Add-DeactivatedTargets {
    param($State, [string[]]$Targets)
    $all = @()
    if ($State.PSObject.Properties['DeactivatedTargets'] -and $State.DeactivatedTargets) { $all = @($State.DeactivatedTargets | ForEach-Object { [string]$_ }) }
    foreach ($t in $Targets) { if ($t -and ($all -notcontains $t)) { $all += $t } }
    $State | Add-Member -NotePropertyName DeactivatedTargets -NotePropertyValue $all -Force
    Write-VddState -StateDirectory $StateDirectory -State $State
}

function Invoke-Rollback {
    param($State)
    Write-VddLog 'Rolling back to the saved display setup' 'WARN'
    # Turn the driver off first (if it was off before), so the layout below is applied to the
    # physical displays only. There is no driver device with -StreamDisplay.
    $dropVirtual = $false
    try {
        if ($State -and $State.DeviceInstanceId -and -not $State.DeviceWasEnabled) {
            $dropVirtual = $true
            if (Test-VddDeviceEnabled -InstanceId $State.DeviceInstanceId) {
                Disable-VddDevice -InstanceId $State.DeviceInstanceId
                Start-Sleep -Seconds 1
            }
        }
    } catch { Write-VddLog "Could not disable the virtual display device: $_" 'ERROR' }
    $restored = $false
    try {
        if ($State -and $State.Layout) {
            $restored = Restore-VddSavedLayout -State $State -MonitorIdPattern $MonitorIdPattern -StreamTarget $streamTarget -DropVirtual:$dropVirtual
        }
    } catch { Write-VddLog "Layout restore failed: $_" 'ERROR' }
    if (-not $restored) {
        try { [void](Restore-VddDisplayDatabase -MonitorIdPattern $MonitorIdPattern -StreamTarget $streamTarget) } catch { Write-VddLog "Database restore failed: $_" 'ERROR' }
    }
    if ($streamTarget) {
        try {
            if (-not (Disable-VddStreamDisplay -StreamTarget $streamTarget -MonitorIdPattern $MonitorIdPattern)) { Write-VddLog 'The stream display is still on' 'ERROR' }
        } catch { Write-VddLog "Could not turn the stream display off: $_" 'ERROR' }
    }
    Write-VddDisplayList 'Displays after rollback:'
}

Write-VddLog '===== Connect-VirtualDisplay start ====='
Write-VddLog ("User={0}\{1} Admin={2} PS={3}" -f $env:USERDOMAIN, $env:USERNAME, (Test-VddAdmin), $PSVersionTable.PSVersion)
try { Write-VddSunshineEnvironment } catch { Write-VddLog "Could not log the Sunshine environment: $($_.Exception.Message)" 'WARN' }
try { Write-VddDesktopAccess } catch { Write-VddLog "Could not check desktop access: $($_.Exception.Message)" 'WARN' }

$state = $null
$streamTarget = ''
$changesStarted = $false
try {
    $w = [int](Read-ClientValue 'SUNSHINE_CLIENT_WIDTH' $Width)
    $h = [int](Read-ClientValue 'SUNSHINE_CLIENT_HEIGHT' $Height)
    $fps = [double](Read-ClientValue 'SUNSHINE_CLIENT_FPS' $RefreshRate)
    $hz = [int][math]::Round($fps)
    $client = $env:SUNSHINE_CLIENT_NAME
    if (-not $client) { $client = 'unnamed client' }
    Write-VddLog "Mode requested by ${client}: ${w}x${h}@${fps}"

    if ($PhysicalDisplayToKeep) { $KeepOnePhysicalDisplay = $true }
    if ($DisablePhysicalDisplays -and $KeepOnePhysicalDisplay) {
        throw '-DisablePhysicalDisplays and -KeepOnePhysicalDisplay/-PhysicalDisplayToKeep cannot be combined: choose all physical displays off, or exactly one kept on'
    }
    if ($KeepOnePhysicalDisplay) {
        $keepText = 'the least demanding one'
        if ($PhysicalDisplayToKeep) { $keepText = "'$PhysicalDisplayToKeep'" }
        Write-VddLog "Keeping one physical display on while streaming: $keepText"
    }

    if (-not (Test-VddAdmin)) {
        throw 'Administrator rights are required (enable "elevated" on the Sunshine prep command)'
    }
    # A triple-Esc listener left over from an earlier session must not start a restore while this
    # run changes the displays. A new one is started at the end if -DisablePhysicalDisplays is set.
    try { [void](Stop-VddEscapeListener -StateDirectory $StateDirectory) } catch { Write-VddLog "Could not stop the triple-Esc listener: $($_.Exception.Message)" 'WARN' }

    $deviceId = ''
    $deviceEnabled = $false
    if ($StreamDisplay) {
        $streamTarget = Resolve-VddStreamDisplay -Name $StreamDisplay -MonitorIdPattern $MonitorIdPattern
        if (-not $streamTarget) {
            throw "No connected monitor matches -StreamDisplay '$StreamDisplay'. Connected monitors:`n$(Format-VddMonitorList @(Get-VddMonitorList -MonitorIdPattern $MonitorIdPattern))"
        }
        Write-VddLog "Streaming the physical display '$StreamDisplay' instead of a virtual one: $streamTarget"
    } else {
        $settingsPath = Resolve-VddSettingsPath -Override $VddSettingsPath
        Write-VddLog "Driver settings file: $settingsPath"
        $device = Get-VddDevice -HardwareIds $DeviceHardwareId -FriendlyNames $DeviceFriendlyName
        Write-VddLog "Driver device: $($device.FriendlyName) [$($device.InstanceId)] status=$($device.Status)"
        $deviceId = $device.InstanceId
        $deviceEnabled = $device.Status -eq 'OK'
    }
    Write-VddDisplayList 'Displays before changes:'
    $physicalBefore = @{}
    try { $physicalBefore = Get-VddPhysicalDisplayMap -MonitorIdPattern $MonitorIdPattern -StreamTarget $streamTarget } catch { Write-VddLog "Could not list the physical displays: $($_.Exception.Message)" 'WARN' }
    $keepAllPhysical = -not $DisablePhysicalDisplays -and -not $KeepOnePhysicalDisplay

    $state = Read-VddState -StateDirectory $StateDirectory
    if ($state) {
        # The previous session's undo did not run. Its snapshot describes the real original
        # layout; taking a new one now could capture the virtual display as primary.
        Write-VddLog "Found saved state from $($state.CreatedAt) (previous undo did not run); keeping it" 'WARN'
        # That session may have streamed the other kind of display.
        if ($deviceId -and -not $state.DeviceInstanceId) {
            $state.DeviceInstanceId = $deviceId
            $state.DeviceWasEnabled = $deviceEnabled
        }
        $savedTarget = ''
        if ($state.PSObject.Properties['StreamTarget']) { $savedTarget = [string]$state.StreamTarget }
        # A scale saved for another display must not be put back on this one.
        if ($savedTarget -ne $streamTarget) { $state | Add-Member -NotePropertyName Scale -NotePropertyValue $null -Force }
    } else {
        $snapshot = [SunshineVdd.Ccd]::Query($true)
        $state = [pscustomobject][ordered]@{
            Version          = 1
            CreatedAt        = (Get-Date).ToString('o')
            DeviceInstanceId = $deviceId
            DeviceWasEnabled = $deviceEnabled
            Layout           = (ConvertTo-VddSnapshotRecord $snapshot)
            # Monitor device paths of the saved paths, so the layout can be matched to the
            # monitors again after adapter IDs change (driver restart, reboot).
            LayoutTargets    = @(Get-VddSnapshotTargets -Snapshot $snapshot)
            Displays         = @(Get-VddDisplays | Where-Object { $_.Attached } | ForEach-Object { Format-VddDisplay $_ })
            Applied          = $false
        }
        Write-VddLog "Saved display layout ($($snapshot.PathCount) active paths) and driver state to $StateDirectory"
    }
    # Tells every kind of undo, such as triple-Esc or a manual one, which display to turn off.
    $state | Add-Member -NotePropertyName StreamDisplay -NotePropertyValue $StreamDisplay -Force
    $state | Add-Member -NotePropertyName StreamTarget -NotePropertyValue $streamTarget -Force
    Write-VddState -StateDirectory $StateDirectory -State $state

    $changesStarted = $true
    if ($streamTarget) {
        # From here on $vdd is the stream display, which is treated like the virtual one.
        $vdd = Enable-VddStreamDisplay -StreamTarget $streamTarget -TimeoutSeconds $DisplayWaitSeconds -AccessWaitSeconds 5
        Write-VddLog ('Stream display: ' + (Format-VddDisplay $vdd))
        Set-VddClosestMode -GdiName $vdd.DeviceName -Width $w -Height $h -RefreshRate $hz
        # The mode it got is the one to expect and to scale for.
        $now = @(Get-VddDisplays | Where-Object { $_.DeviceName -eq $vdd.DeviceName })[0]
        $w = $now.Width
        $h = $now.Height
    } else {
        $settingsChanged = Set-VddModeAvailable -Path $settingsPath -Width $w -Height $h -RefreshRate $fps
        if (-not (Test-VddDeviceEnabled -InstanceId $device.InstanceId)) {
            Enable-VddDevice -InstanceId $device.InstanceId
        } elseif ($settingsChanged) {
            # The driver reads vdd_settings.xml when it starts, so restart it to pick up the new mode.
            Write-VddLog 'Restarting the driver so it reads the new mode'
            Disable-VddDevice -InstanceId $device.InstanceId
            Start-Sleep -Seconds 2
            Enable-VddDevice -InstanceId $device.InstanceId
        }

        $vdd = Wait-VirtualDisplay -TimeoutSeconds $DisplayWaitSeconds
        Write-VddLog ('Virtual display: ' + (Format-VddDisplay $vdd))
        # What Windows did by itself when the virtual display appeared: it applies the layout its
        # display database remembers for this set of monitors.
        Write-VddDisplayList 'Displays after the virtual display appeared:'
        try { Write-VddDatabaseLayout } catch { Write-VddLog "Could not read the Windows display database layout: $($_.Exception.Message)" 'WARN' }

        $r = [SunshineVdd.Gdi]::SetMode($vdd.DeviceName, $w, $h, $hz, $true)
        if ($r -ne 0) {
            Write-VddLog ("Mode ${w}x${h}@${hz} rejected ({0}). Modes offered: {1}" -f (Get-VddDispChangeText $r), (([SunshineVdd.Gdi]::GetModes($vdd.DeviceName)) -join ', ')) 'WARN'
            $r = [SunshineVdd.Gdi]::SetMode($vdd.DeviceName, $w, $h, 0, $true)
            if ($r -ne 0) { throw "The virtual display does not offer ${w}x${h} ($(Get-VddDispChangeText $r))" }
            Write-VddLog "Falling back to ${w}x${h} at the driver's default refresh rate" 'WARN'
            $hz = 0
        }
        $r = [SunshineVdd.Gdi]::SetMode($vdd.DeviceName, $w, $h, $hz, $false)
        if ($r -ne 0) { throw "Setting ${w}x${h}@${hz} on $($vdd.DeviceName) failed ($(Get-VddDispChangeText $r))" }
        Write-VddLog "Set $($vdd.DeviceName) to ${w}x${h}@${hz}"
    }

    # Without options every physical display that was on before connect stays on. Windows may
    # have turned some off when the virtual display appeared (a layout remembered from an earlier
    # session), so check each one and, if any is off, apply the saved physical layout plus the
    # virtual display.
    $expectedPhysical = @()
    if ($keepAllPhysical) {
        try {
            $match = Get-VddSavedLayoutMatch -State $state -MonitorIdPattern $MonitorIdPattern -StreamTarget $streamTarget -DropVirtual
            $expectedPhysical = @($match.Targets | Select-Object -Unique)
            $physicalNow = Get-VddPhysicalDisplayMap -VirtualGdiName $vdd.DeviceName -MonitorIdPattern $MonitorIdPattern
            $offNow = @()
            foreach ($t in $expectedPhysical) {
                $c = $null
                if ($physicalNow.ContainsKey($t)) { $c = $physicalNow[$t] }
                if (-not $c) { $offNow += $t }
                Write-VddLog ("Physical display {0}: on before connect; {1} now" -f (Get-VddMonitorIdFromPath $t), (Format-VddPhysicalState $c))
            }
            if ($offNow.Count -gt 0) {
                Write-VddLog "$($offNow.Count) physical display(s) that were on before connect are off now; turning them back on" 'WARN'
                try {
                    Set-VddStreamLayout -Match $match -VirtualGdiName $vdd.DeviceName
                } catch {
                    Write-VddLog "Could not turn the physical displays back on: $($_.Exception.Message)" 'ERROR'
                }
            }
        } catch {
            Write-VddLog "Could not check the physical displays: $($_.Exception.Message)" 'WARN'
        }
    }

    $current = @(Get-VddDisplays | Where-Object { $_.DeviceName -eq $vdd.DeviceName })[0]
    if (-not $current.Primary) {
        Set-VddPrimaryDisplay -GdiName $vdd.DeviceName
        Write-VddLog "Made $($vdd.DeviceName) the primary display"
    }

    $keptPhysical = $null
    if ($DisablePhysicalDisplays) {
        $off = @(Disable-VddOtherDisplays -KeepGdiName $vdd.DeviceName)
        Add-DeactivatedTargets -State $state -Targets $off
        Write-VddLog 'Deactivated the other displays'
    } elseif ($KeepOnePhysicalDisplay) {
        $keptPhysical = Select-VddPhysicalDisplayToKeep -VirtualGdiName $vdd.DeviceName -MonitorIdPattern $MonitorIdPattern -Preferred $PhysicalDisplayToKeep
        if (-not $keptPhysical) {
            Write-VddLog 'No physical display is active; nothing to keep or deactivate' 'WARN'
        } else {
            # Put the kept display right next to the virtual one (which is primary at (0,0)), on the
            # side it was on, top edges aligned, so the mouse can always reach it. Its mode is not
            # touched.
            # Positions are relative to the virtual display, which Disable-VddOtherDisplays puts at (0,0).
            $vddNow = @(Get-VddDisplays | Where-Object { $_.DeviceName -eq $vdd.DeviceName })[0]
            $keepY = 0
            if (($keptPhysical.X - $vddNow.X + $keptPhysical.Width / 2) -lt ($vddNow.Width / 2)) {
                $keepX = -$keptPhysical.Width
            } else {
                $keepX = $vddNow.Width
            }
            $off = @(Disable-VddOtherDisplays -KeepGdiName $vdd.DeviceName -KeepTarget $keptPhysical.Target -KeepX $keepX -KeepY $keepY)
            Add-DeactivatedTargets -State $state -Targets $off
            Write-VddLog "Kept $($keptPhysical.MonitorId) ($($keptPhysical.Name)) on next to the virtual display; deactivated $($off.Count) other display(s)"
        }
    }

    Start-Sleep -Milliseconds 500
    Write-VddDisplayList 'Displays after changes:'
    $final = @(Get-VddDisplays | Where-Object { $_.DeviceName -eq $vdd.DeviceName })[0]
    if (-not $final.Attached -or -not $final.Primary) {
        throw "Verification failed: $($vdd.DeviceName) is not the attached primary display"
    }
    if ($final.Width -ne $w -or $final.Height -ne $h) {
        Write-VddLog "The streamed display reports $($final.Width)x$($final.Height), expected ${w}x${h}" 'WARN'
    }
    if ($keptPhysical -and -not (@(Get-VddDisplays | Where-Object { $_.Attached -and $_.DeviceName -eq $keptPhysical.GdiName }).Count)) {
        Write-VddLog "The kept physical display $($keptPhysical.MonitorId) ($($keptPhysical.GdiName)) is not on the desktop" 'WARN'
    }
    if ($keepAllPhysical) {
        try {
            $physicalAfter = Get-VddPhysicalDisplayMap -VirtualGdiName $vdd.DeviceName -MonitorIdPattern $MonitorIdPattern
            $stillOff = 0
            foreach ($t in $expectedPhysical) {
                $b = $null; $a = $null
                if ($physicalBefore.ContainsKey($t)) { $b = $physicalBefore[$t] }
                if ($physicalAfter.ContainsKey($t)) { $a = $physicalAfter[$t] }
                $name = (Get-VddMonitorIdFromPath $t)
                if ($a) { $name = "$name ($($a.Name))" } elseif ($b) { $name = "$name ($($b.Name))" }
                $level = 'INFO'
                if (-not $a) { $level = 'WARN'; $stillOff++ }
                Write-VddLog ("Physical display {0}: before {1}; after {2}" -f $name, (Format-VddPhysicalState $b), (Format-VddPhysicalState $a)) $level
            }
            if ($stillOff -gt 0) {
                Write-VddLog "$stillOff physical display(s) that were on before connect are still off; the stream goes ahead" 'WARN'
            } else {
                Write-VddLog "All $($expectedPhysical.Count) physical display(s) that were on before connect are on"
            }
        } catch {
            Write-VddLog "Could not check the physical displays after the changes: $($_.Exception.Message)" 'WARN'
        }
    }

    # Scaling is best effort: it uses an undocumented Windows API, so a failure is logged and the
    # stream goes ahead at whatever scale Windows chose.
    if (-not $NoScaling) {
        try {
            $wanted = $Scale
            if ($wanted -le 0) { $wanted = Get-VddScaleForResolution -Width $w -Height $h -ConfigPath $ScalingConfigPath }
            if ($wanted -gt 0) {
                $before = Get-VddDpiScale -GdiName $vdd.DeviceName
                Write-VddLog ("Scale of $($vdd.DeviceName) before: current {0}%, recommended {1}%, maximum {2}%" -f $before.Current, $before.Recommended, $before.Maximum)
                if (-not ($state.PSObject.Properties['Scale'] -and $state.Scale)) {
                    # Keep the first saved value if an earlier session's undo never ran.
                    $state | Add-Member -NotePropertyName Scale -NotePropertyValue ([pscustomobject]@{
                            DeviceName = $vdd.DeviceName
                            Previous   = $before.Current
                        }) -Force
                    Write-VddState -StateDirectory $StateDirectory -State $state
                }
                [void](Set-VddDpiScale -GdiName $vdd.DeviceName -Percent $wanted)
            }
        } catch {
            Write-VddLog "Could not set display scaling (continuing without it): $($_.Exception.Message)" 'WARN'
        }
    }

    $state.Applied = $true
    Write-VddState -StateDirectory $StateDirectory -State $state

    # Triple-Esc recovery, so the person at the PC isn't locked out if the stream fails or the undo
    # command never runs. Best effort: the stream goes ahead without it.
    if ($DisablePhysicalDisplays) {
        if ($NoEscapeRecovery) {
            Write-VddLog 'Triple-Esc recovery is off (-NoEscapeRecovery)'
        } else {
            try {
                [void](Start-VddEscapeListener -StateDirectory $StateDirectory -ScriptPath (Join-Path $scriptDir 'Watch-EscapeRecovery.ps1') -Parameters @{
                        StateDirectory     = $StateDirectory
                        LogPath            = $LogPath
                        Session            = (Get-VddStateSessionId -StateDirectory $StateDirectory)
                        WindowSeconds      = $EscapeWindowSeconds
                        LogKeyEvents       = [bool]$EscapeRecoveryDebug
                        DeviceHardwareId   = $DeviceHardwareId
                        DeviceFriendlyName = $DeviceFriendlyName
                        AdapterName        = $AdapterName
                        MonitorIdPattern   = $MonitorIdPattern
                    })
                Write-VddLog "Triple-Esc recovery is on: pressing Esc 3 times within $EscapeWindowSeconds s on a keyboard connected to this PC restores the physical displays"
            } catch {
                Write-VddLog "Could not start the triple-Esc recovery listener (continuing without it): $($_.Exception.Message)" 'WARN'
            }
        }
    }
    Invoke-VddMods -Phase Connect -ScriptDirectory $scriptDir -StateDirectory $StateDirectory
    Write-VddLog '===== Connect-VirtualDisplay done ====='
    exit 0
} catch {
    Write-VddLog "Setup failed: $($_.Exception.Message)" 'ERROR'
    Write-VddLog "At: $($_.InvocationInfo.PositionMessage)" 'DEBUG'
    if ($_.ScriptStackTrace) { Write-VddLog "Stack: $($_.ScriptStackTrace)" 'DEBUG' }
    if ($changesStarted) {
        Invoke-Rollback -State $state
        try { Remove-VddState -StateDirectory $StateDirectory } catch { Write-VddLog "Could not remove state: $_" 'WARN' }
    }
    Write-VddLog '===== Connect-VirtualDisplay failed ====='
    if ($ContinueOnError) { exit 0 }
    exit 1
}
