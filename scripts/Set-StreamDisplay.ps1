<#
.SYNOPSIS
    Lists the connected monitors, or turns the one used for -StreamDisplay off or on.

.DESCRIPTION
    install.ps1 runs this to list the connected monitors (-List), to check the -StreamDisplay value (-Find), to turn that display off until a
    stream starts (-Off), and to turn it on again when the option is no longer used (-On). Windows
    remembers the result of -Off and -On. During a stream, Connect-VirtualDisplay.ps1 and
    Disconnect-VirtualDisplay.ps1 switch the display themselves.

    Run it at the PC: Remote Desktop has its own displays. Exits with code 1 on failure.

.EXAMPLE
    # Which value to pass to -StreamDisplay:
    powershell.exe -NoProfile -ExecutionPolicy Bypass -File Set-StreamDisplay.ps1 -List
#>
[CmdletBinding(DefaultParameterSetName = 'List')]
param(
    # Show the monitor ID, name and state of every connected monitor. The default.
    [Parameter(ParameterSetName = 'List')][switch]$List,
    # With -List: write the monitors and their device paths as JSON, for install.ps1's questions.
    [Parameter(ParameterSetName = 'List')][switch]$Json,
    # Check that -Name matches exactly one connected monitor.
    [Parameter(ParameterSetName = 'Find', Mandatory)][switch]$Find,
    [Parameter(ParameterSetName = 'Off', Mandatory)][switch]$Off,
    [Parameter(ParameterSetName = 'On', Mandatory)][switch]$On,
    # Monitor ID such as IDVED11, friendly name, or monitor device path; wildcards work.
    [Parameter(ParameterSetName = 'Find', Mandatory)]
    [Parameter(ParameterSetName = 'Off', Mandatory)]
    [Parameter(ParameterSetName = 'On', Mandatory)]
    [string]$Name,
    # Text in the virtual monitor's device ID; that monitor is left out.
    [string]$MonitorIdPattern = 'MTT1337',
    # Default: %ProgramData%\SunshineVirtualDisplay\logs\sunshine-vdd.log.
    [string]$LogPath
)

$ErrorActionPreference = 'Stop'
try {
    Import-Module (Join-Path $PSScriptRoot 'SunshineVdd.psm1') -Force -DisableNameChecking
    if ($Off -or $On) {
        if (-not $LogPath) { $LogPath = Join-Path $env:ProgramData 'SunshineVirtualDisplay\logs\sunshine-vdd.log' }
        Initialize-VddLog -Path $LogPath
    }

    $monitors = @(Get-VddMonitorList -MonitorIdPattern $MonitorIdPattern)
    if (-not $Name) {
        if ($monitors.Count -eq 0) { throw 'No monitors found. Run this at the PC, not through Remote Desktop' }
        if ($Json) {
            ConvertTo-Json -InputObject $monitors -Compress
            exit 0
        }
        Write-Host 'Connected monitors. Pass a monitor ID or name to -StreamDisplay:'
        Write-Host ''
        Write-Host ('  {0,-12} {1,-20} {2}' -f 'Monitor ID', 'Name', 'State')
        foreach ($m in $monitors) {
            Write-Host ('  {0,-12} {1,-20} {2}' -f $m.MonitorId, $m.Name, $m.State)
            if (@($monitors | Where-Object { $_.MonitorId -eq $m.MonitorId }).Count -gt 1) {
                Write-Host "      not the only one with this ID; use its device path: $($m.Target)"
            }
        }
        exit 0
    }

    $found = @(Find-VddStreamDisplay -Name $Name -MonitorIdPattern $MonitorIdPattern)
    if ($found.Count -eq 0) { throw "No connected monitor matches '$Name'. Connected monitors:`n$(Format-VddMonitorList $monitors)" }
    if ($Find) {
        if ($found.Count -gt 1) { throw "'$Name' matches $($found.Count) monitors; use the device path at the end of its line:`n$(Format-VddMonitorList $found)" }
        Write-Host "    Found $($found[0].MonitorId) `"$($found[0].Name)`", now $($found[0].State)"
        if ($monitors.Count -eq 1) { Write-Host '    WARNING: it is the only monitor connected, so it stays on: Windows needs one' -ForegroundColor Yellow }
        exit 0
    }

    # The same choice as for a stream, if there is more than one match.
    $target = Resolve-VddStreamDisplay -Name $Name -MonitorIdPattern $MonitorIdPattern
    if ($Off) {
        if (-not (Disable-VddStreamDisplay -StreamTarget $target -MonitorIdPattern $MonitorIdPattern -AccessWaitSeconds 10)) { throw "Could not turn $target off" }
    } else {
        [void](Enable-VddStreamDisplay -StreamTarget $target -AccessWaitSeconds 10 -Save)
        Write-VddLog "Turned on $target"
    }
    exit 0
} catch {
    Write-Host "    $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
