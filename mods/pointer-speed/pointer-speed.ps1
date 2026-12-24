<#
.SYNOPSIS
    Mod: change the Windows pointer speed for the stream, and put it back afterwards.

.DESCRIPTION
    Off by default; enable it in mods.json. Moonlight sends raw mouse movement, so the client's own
    tracking speed has no effect and Windows' pointer speed decides. The change is not written to the
    user's mouse settings, so signing out or restarting Windows also undoes it.

    Settings in mods.json:
      speed    1 to 20, as in Windows' mouse settings. 10 is 1x, 12 is 1.5x and 14 is 2x. Default 12.
      clients  Names of the Moonlight clients to change it for, as paired in Sunshine. Case is
               ignored. Missing or empty = every client.
#>
param(
    [Parameter(Mandatory)][ValidateSet('Connect', 'Disconnect')][string]$Phase,
    $Settings,
    [Parameter(Mandatory)][string]$StatePath
)

$ErrorActionPreference = 'Stop'

# The tests define a stand-in for this type first, so that they don't change the real pointer speed.
if (-not ('SunshineVddMods.PointerSpeed' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
namespace SunshineVddMods {
    public static class PointerSpeed {
        [DllImport("user32.dll", EntryPoint = "SystemParametersInfoW", SetLastError = true)]
        static extern bool GetParameter(uint action, uint param, out int value, uint flags);
        // SPI_SETMOUSESPEED takes the speed itself in the pointer argument.
        [DllImport("user32.dll", EntryPoint = "SystemParametersInfoW", SetLastError = true)]
        static extern bool SetParameter(uint action, uint param, IntPtr value, uint flags);
        public static int Get() {
            int speed;
            if (!GetParameter(0x0070, 0, out speed, 0)) throw new Win32Exception(Marshal.GetLastWin32Error());
            return speed;
        }
        // Flags 0: for this Windows session only, not saved to the user's settings.
        public static void Set(int speed) {
            if (!SetParameter(0x0071, 0, new IntPtr(speed), 0)) throw new Win32Exception(Marshal.GetLastWin32Error());
        }
    }
}
'@
}

# Strict mode is on, so a setting that may be missing is looked up by name.
function Get-Setting([string]$Name) {
    if ($Settings -is [System.Management.Automation.PSCustomObject] -and $Settings.PSObject.Properties[$Name]) {
        return $Settings.PSObject.Properties[$Name].Value
    }
}

function Restore-Speed {
    if (-not (Test-Path -LiteralPath $StatePath)) { return }
    $old = [IO.File]::ReadAllText($StatePath) | ConvertFrom-Json
    # Anything else was set after the mod's change, or Windows was restarted since: leave it alone.
    $current = [SunshineVddMods.PointerSpeed]::Get()
    if ($current -eq $old.Applied) {
        [SunshineVddMods.PointerSpeed]::Set($old.Previous)
        Write-Output "Pointer speed put back to $($old.Previous)"
    } else {
        Write-Output "Pointer speed is $current, not the $($old.Applied) this mod set; left alone"
    }
    Remove-Item -LiteralPath $StatePath -Force
}

# On connect, this undoes a session whose undo never ran.
Restore-Speed
if ($Phase -eq 'Disconnect') { return }

$clients = @(Get-Setting 'clients' | Where-Object { $_ })
if ($clients.Count -gt 0 -and $clients -notcontains $env:SUNSHINE_CLIENT_NAME) {
    Write-Output "Skipped, client '$($env:SUNSHINE_CLIENT_NAME)' is not in its clients list"
    return
}
$value = Get-Setting 'speed'
if ($null -eq $value) { $value = 12 }
$speed = 0
if (-not [int]::TryParse("$value", [ref]$speed) -or $speed -lt 1 -or $speed -gt 20) {
    throw "speed must be a whole number from 1 to 20, not '$value'"
}
$previous = [SunshineVddMods.PointerSpeed]::Get()
if ($previous -eq $speed) { Write-Output "Pointer speed is already $speed"; return }
# Recorded first, so that a change is never left without its undo.
$record = [pscustomobject]@{ Previous = $previous; Applied = $speed }
[IO.File]::WriteAllText($StatePath, ($record | ConvertTo-Json), (New-Object System.Text.UTF8Encoding($false)))
[SunshineVddMods.PointerSpeed]::Set($speed)
Write-Output "Pointer speed set to $speed (was: $previous)"
