<#
.SYNOPSIS
    Sunshine "undo" prep command: restore the display layout saved by Connect-VirtualDisplay.ps1.

.DESCRIPTION
    Restores the virtual display's previous Windows scale and the display layout saved when the
    stream started, then disables the Virtual Display Driver device again if it was disabled before.
    If the saved layout cannot be applied (for example after a reboot, when adapter IDs change),
    Windows is asked to apply the layout it remembers for the displays that are connected, which
    brings back the normal physical monitor setup.

    Requires administrator rights (set "elevated": true on the Sunshine prep command).

.EXAMPLE
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File Disconnect-VirtualDisplay.ps1
#>
[CmdletBinding()]
param(
    # Leave the driver's device enabled even if it was disabled before the stream.
    [switch]$KeepDriverEnabled,
    # Disable the driver's device even when no saved state exists (recovery after a lost state file).
    [switch]$DisableDriver,
    [string[]]$DeviceHardwareId = @('Root\MttVDD'),
    [string[]]$DeviceFriendlyName = @('Virtual Display Driver', 'IddSampleDriver Device HDR'),
    [string]$StateDirectory = (Join-Path $env:ProgramData 'SunshineVirtualDisplay\state'),
    [string]$LogPath = (Join-Path $env:ProgramData 'SunshineVirtualDisplay\logs\sunshine-vdd.log')
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'SunshineVdd.psm1') -Force -DisableNameChecking

Initialize-VddLog -Path $LogPath
Write-VddLog '===== Disconnect-VirtualDisplay start ====='
Write-VddLog ("User={0}\{1} Admin={2} PS={3}" -f $env:USERDOMAIN, $env:USERNAME, (Test-VddAdmin), $PSVersionTable.PSVersion)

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
            if ($device.Status -eq 'OK') { Disable-VddDevice -InstanceId $device.InstanceId; Start-Sleep -Seconds 1 }
            [void](Restore-VddDisplayDatabase)
            Write-VddDisplayList 'Displays after restore:'
        }
        Write-VddLog '===== Disconnect-VirtualDisplay done ====='
        exit 0
    }
    Write-VddLog "Saved state from $($state.CreatedAt); device $($state.DeviceInstanceId) was enabled before: $($state.DeviceWasEnabled)"

    # Put the virtual display's scale back while it is still active. Best effort: the API is
    # undocumented, so a failure is logged and the rest of the restore continues.
    if ($state.PSObject.Properties['Scale'] -and $state.Scale -and $state.Scale.Previous) {
        try {
            Write-VddLog "Restoring $($state.Scale.DeviceName) scale to $($state.Scale.Previous)%"
            [void](Set-VddDpiScale -GdiName $state.Scale.DeviceName -Percent ([int]$state.Scale.Previous))
        } catch {
            Write-VddLog "Could not restore display scaling: $($_.Exception.Message)" 'WARN'
        }
    }

    $restored = $false
    try {
        $restored = Restore-VddDisplayConfig -Snapshot (ConvertFrom-VddSnapshotRecord $state.Layout)
    } catch {
        Write-VddLog "Layout restore failed: $($_.Exception.Message)" 'WARN'
    }

    $disableError = $null
    if (-not $state.DeviceWasEnabled -and -not $KeepDriverEnabled) {
        try {
            if (Test-VddDeviceEnabled -InstanceId $state.DeviceInstanceId) {
                Disable-VddDevice -InstanceId $state.DeviceInstanceId
                Start-Sleep -Seconds 1
            }
        } catch {
            $disableError = $_.Exception.Message
            Write-VddLog "Could not disable the virtual display device: $disableError" 'ERROR'
        }
    }

    if (-not $restored) {
        # With the virtual display gone, Windows' remembered layout for the remaining monitors
        # is the normal desktop.
        [void](Restore-VddDisplayDatabase)
    }

    Write-VddDisplayList 'Displays after restore:'
    if ($disableError) { throw "Display layout handled, but disabling the driver failed: $disableError" }
    Remove-VddState -StateDirectory $StateDirectory
    Write-VddLog '===== Disconnect-VirtualDisplay done ====='
    exit 0
} catch {
    Write-VddLog "Restore failed: $($_.Exception.Message)" 'ERROR'
    if ($_.ScriptStackTrace) { Write-VddLog "Stack: $($_.ScriptStackTrace)" 'DEBUG' }
    Write-VddLog '===== Disconnect-VirtualDisplay failed (state kept for a retry) ====='
    exit 1
}
