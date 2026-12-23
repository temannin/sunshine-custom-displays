# install.ps1 - install or uninstall the Sunshine virtual display prep commands.
#
#   Install:    irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/install.ps1 | iex
#   Options:    & ([scriptblock]::Create((irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/install.ps1))) -KeepOnePhysicalDisplay
#   Uninstall:  & ([scriptblock]::Create((irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/install.ps1))) -Uninstall
#
# What it does:
#   1. Relaunches itself elevated if needed (one UAC prompt).
#   2. Downloads the connect/disconnect scripts (and the triple-Esc recovery listener that
#      -DisablePhysicalDisplays uses) into %ProgramData%\SunshineVirtualDisplay, plus a
#      default scaling.json and mods.json if missing (existing ones are never overwritten).
#   3. Backs up sunshine.conf, then adds or updates only this project's global_prep_cmd entry,
#      keeping every other prep command as it was.
#   4. Restarts the Sunshine service so it reads the new configuration.
# With -StreamDisplay, sessions use a physical display such as an HDMI dummy plug instead of a
# virtual one, and the installer turns that display off until a stream starts. -ListDisplays shows the
# values it accepts. Uninstalling, or rerunning without the option, turns the display on again.
# -Uninstall restores the display if a session is still active, removes the entry, restarts
# Sunshine, and deletes the scripts.
#
# The file is meant to run through Invoke-Expression, so it never calls `exit` (that would close
# the caller's shell) and does not rely on $PSScriptRoot.

param(
    [switch]$Uninstall,
    # Passed to Connect-VirtualDisplay.ps1: turn off physical monitors while streaming.
    [switch]$DisablePhysicalDisplays,
    # Passed to Connect-VirtualDisplay.ps1: keep one physical monitor (the least demanding one) on
    # while streaming and turn off the others. Cannot be combined with -DisablePhysicalDisplays.
    [switch]$KeepOnePhysicalDisplay,
    # Passed to Connect-VirtualDisplay.ps1 (implies -KeepOnePhysicalDisplay): the monitor to keep on,
    # e.g. its monitor ID DELA0A3.
    [string]$PhysicalDisplayToKeep,
    # Passed to both scripts: stream this physical display (e.g. an HDMI dummy plug) instead of a
    # virtual one, and keep it off when no stream is running. Its monitor ID, e.g. IDVED11, or name.
    [string]$StreamDisplay,
    # Only list the connected monitors with their monitor IDs and names; install nothing.
    [switch]$ListDisplays,
    # Branch, tag, or commit to download the scripts from.
    [string]$Ref = 'main',
    [string]$Repository = 'temannin/sunshine-custom-displays',
    [string]$InstallDirectory = (Join-Path $env:ProgramData 'SunshineVirtualDisplay'),
    # Default: derived from the SunshineService install path, else %ProgramFiles%\Sunshine\config\sunshine.conf.
    [string]$SunshineConfigPath,
    [string]$ServiceName = 'SunshineService',
    [switch]$NoServiceRestart,
    # Internal: set when the script relaunched itself elevated.
    [switch]$Elevated
)

function Invoke-SunshineVddInstaller {
    param($Options)

    $ErrorActionPreference = 'Stop'
    $scriptFiles = @('SunshineVdd.psm1', 'Connect-VirtualDisplay.ps1', 'Disconnect-VirtualDisplay.ps1', 'Watch-EscapeRecovery.ps1', 'Set-StreamDisplay.ps1')
    $settingsFiles = @('scaling.json', 'mods.json')
    $rawBase = "https://raw.githubusercontent.com/$($Options.Repository)/$($Options.Ref)"

    function Write-Step([string]$Message) { Write-Host "==> $Message" -ForegroundColor Cyan }
    function Write-Note([string]$Message) { Write-Host "    $Message" }
    function Write-Problem([string]$Message) { Write-Host "    WARNING: $Message" -ForegroundColor Yellow }

    function Test-Admin {
        $p = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
        return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    }

    function ConvertTo-PsLiteral([string]$Value) { return "'" + ($Value -replace "'", "''") + "'" }

    function Start-ElevatedCopy {
        $argText = @('-Elevated')
        if ($Options.Uninstall) { $argText += '-Uninstall' }
        if ($Options.DisablePhysicalDisplays) { $argText += '-DisablePhysicalDisplays' }
        if ($Options.KeepOnePhysicalDisplay) { $argText += '-KeepOnePhysicalDisplay' }
        if ($Options.PhysicalDisplayToKeep) { $argText += '-PhysicalDisplayToKeep ' + (ConvertTo-PsLiteral $Options.PhysicalDisplayToKeep) }
        if ($Options.StreamDisplay) { $argText += '-StreamDisplay ' + (ConvertTo-PsLiteral $Options.StreamDisplay) }
        if ($Options.NoServiceRestart) { $argText += '-NoServiceRestart' }
        $argText += '-Ref ' + (ConvertTo-PsLiteral $Options.Ref)
        $argText += '-Repository ' + (ConvertTo-PsLiteral $Options.Repository)
        $argText += '-InstallDirectory ' + (ConvertTo-PsLiteral $Options.InstallDirectory)
        $argText += '-ServiceName ' + (ConvertTo-PsLiteral $Options.ServiceName)
        if ($Options.SunshineConfigPath) { $argText += '-SunshineConfigPath ' + (ConvertTo-PsLiteral $Options.SunshineConfigPath) }

        if ($Options.ScriptPath) {
            $invoke = '& ' + (ConvertTo-PsLiteral $Options.ScriptPath)
        } else {
            # Piped through iex: there is no file to relaunch, so download this installer again.
            $invoke = '[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072; ' +
            '& ([scriptblock]::Create((Invoke-RestMethod -UseBasicParsing ' + (ConvertTo-PsLiteral "$rawBase/install.ps1") + ')))'
        }
        $command = $invoke + ' ' + ($argText -join ' ')
        $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
        $exe = (Get-Process -Id $PID).Path
        Write-Step 'Administrator rights are needed; approve the Windows prompt to continue in a new window'
        Start-Process -FilePath $exe -Verb RunAs -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $encoded)
    }

    function Resolve-SunshineConfig {
        if ($Options.SunshineConfigPath) { return $Options.SunshineConfigPath }
        $candidates = @()
        try {
            $svc = Get-ItemProperty -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Services\$($Options.ServiceName)" -Name ImagePath -ErrorAction Stop
            # ImagePath looks like "C:\Program Files\Sunshine\tools\sunshinesvc.exe"
            $exe = ($svc.ImagePath -replace '^\s*"([^"]+)".*$', '$1').Trim()
            $root = Split-Path -Parent (Split-Path -Parent $exe)
            if ($root) { $candidates += (Join-Path $root 'config\sunshine.conf') }
        } catch { }
        $candidates += (Join-Path $env:ProgramFiles 'Sunshine\config\sunshine.conf')
        foreach ($c in $candidates) { if (Test-Path -LiteralPath $c) { return $c } }
        foreach ($c in $candidates) { if (Test-Path -LiteralPath (Split-Path -Parent $c)) { return $c } }
        throw ("Could not find sunshine.conf (looked at: {0}). Re-run with -SunshineConfigPath <path>." -f ($candidates -join ', '))
    }

    function Test-OurEntry($Entry) {
        foreach ($name in @('do', 'undo')) {
            $prop = $Entry.PSObject.Properties[$name]
            if ($prop -and ("$($prop.Value)" -match '(Connect|Disconnect)-VirtualDisplay\.ps1')) { return $true }
        }
        return $false
    }

    # The -StreamDisplay value of this project's entry in sunshine.conf, or '' without one.
    function Get-InstalledStreamDisplay([string]$Path) {
        if (-not (Test-Path -LiteralPath $Path)) { return '' }
        foreach ($line in ([IO.File]::ReadAllText($Path) -split "`r?`n")) {
            if ($line -notmatch '^\s*global_prep_cmd\s*=\s*(.+)$') { continue }
            # Update-SunshineConfig reports a value that can't be parsed.
            try { $parsed = ConvertFrom-Json -InputObject $Matches[1] } catch { return '' }
            foreach ($e in @($parsed)) {
                if ($null -eq $e -or -not (Test-OurEntry $e)) { continue }
                if ("$($e.do)" -match '-StreamDisplay\s+(?:"([^"]+)"|(\S+))') { return "$($Matches[1])$($Matches[2])" }
            }
        }
        return ''
    }

    # Returns $true when sunshine.conf was changed.
    function Update-SunshineConfig([string]$Path, $NewEntry) {
        $text = ''
        if (Test-Path -LiteralPath $Path) { $text = [IO.File]::ReadAllText($Path) }
        $newline = "`n"
        if ($text -match "`r`n") { $newline = "`r`n" }
        $lines = New-Object System.Collections.Generic.List[string]
        if ($text.Length -gt 0) { foreach ($l in ($text -split "`r?`n")) { $lines.Add($l) } }
        # Drop the empty element produced by a trailing newline; it is re-added on write.
        if ($lines.Count -gt 0 -and $lines[$lines.Count - 1] -eq '') { $lines.RemoveAt($lines.Count - 1) }

        $index = -1
        for ($i = 0; $i -lt $lines.Count; $i++) {
            if ($lines[$i] -match '^\s*global_prep_cmd\s*=') {
                if ($index -ge 0) { throw "sunshine.conf contains more than one global_prep_cmd line; fix it by hand first" }
                $index = $i
            }
        }

        $entries = New-Object System.Collections.ArrayList
        if ($index -ge 0) {
            $value = ($lines[$index] -replace '^\s*global_prep_cmd\s*=\s*', '').Trim()
            if ($value) {
                try { $parsed = ConvertFrom-Json -InputObject $value } catch {
                    throw "Could not parse the existing global_prep_cmd value as JSON; fix it by hand first: $value"
                }
                # Assigning first avoids Windows PowerShell 5.1 wrapping the array in another array.
                foreach ($item in @($parsed)) { if ($null -ne $item) { [void]$entries.Add($item) } }
            }
        }

        $kept = New-Object System.Collections.ArrayList
        $removed = 0
        foreach ($e in $entries) { if (Test-OurEntry $e) { $removed++ } else { [void]$kept.Add($e) } }
        if ($removed) { Write-Note "Replacing $removed existing entry/entries from this project" }
        if ($kept.Count) { Write-Note "Keeping $($kept.Count) other global prep command(s)" }
        if ($NewEntry) { [void]$kept.Add($NewEntry) }

        $newLines = New-Object System.Collections.Generic.List[string]
        $newLines.AddRange($lines)
        if ($kept.Count -gt 0) {
            $line = 'global_prep_cmd = ' + (ConvertTo-Json -InputObject @($kept.ToArray()) -Compress -Depth 5)
            if ($index -ge 0) { $newLines[$index] = $line } else { $newLines.Add($line) }
        } elseif ($index -ge 0) {
            $newLines.RemoveAt($index)
        }

        $newText = ''
        if ($newLines.Count -gt 0) { $newText = ($newLines -join $newline) + $newline }
        if ($newText -eq $text) {
            Write-Note 'sunshine.conf already up to date'
            return $false
        }
        if (Test-Path -LiteralPath $Path) {
            $backup = '{0}.bak-{1}' -f $Path, (Get-Date -Format 'yyyyMMdd-HHmmss')
            Copy-Item -LiteralPath $Path -Destination $backup
            Write-Note "Backed up sunshine.conf to $backup"
        }
        [IO.File]::WriteAllText($Path, $newText, (New-Object System.Text.UTF8Encoding($false)))
        Write-Note "Updated $Path"
        return $true
    }

    # Returns $true when Sunshine was restarted, which ends any running session.
    function Restart-Sunshine {
        if ($Options.NoServiceRestart) {
            Write-Problem 'Skipping the Sunshine restart (-NoServiceRestart); restart Sunshine yourself to apply the change'
            return $false
        }
        $svc = Get-Service -Name $Options.ServiceName -ErrorAction SilentlyContinue
        if (-not $svc) {
            Write-Problem "Service $($Options.ServiceName) not found; restart Sunshine yourself to apply the change"
            return $false
        }
        if ($svc.Status -eq 'Running') {
            Write-Step "Restarting $($Options.ServiceName) (active streams will disconnect)"
            Restart-Service -Name $Options.ServiceName -Force
        } else {
            Write-Step "Starting $($Options.ServiceName)"
            Start-Service -Name $Options.ServiceName
        }
        return $true
    }

    # Runs Set-StreamDisplay.ps1 from $Directory in a PowerShell of its own, because the caller's may
    # not allow scripts. Returns whether it succeeded; its output goes to the console.
    function Invoke-StreamDisplayScript([string]$Directory, [string[]]$Arguments) {
        $path = Join-Path $Directory 'Set-StreamDisplay.ps1'
        if (-not (Test-Path -LiteralPath $path)) { return $false }
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $path @Arguments | Out-Host
        return ($LASTEXITCODE -eq 0)
    }

    function Show-Displays {
        $directory = Join-Path ([IO.Path]::GetTempPath()) ('sunshine-displays-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
        try {
            foreach ($f in @('SunshineVdd.psm1', 'Set-StreamDisplay.ps1')) {
                Invoke-WebRequest -UseBasicParsing -Uri "$rawBase/scripts/$f" -OutFile (Join-Path $directory $f)
            }
            if (-not (Invoke-StreamDisplayScript $directory @('-List'))) { throw 'Could not list the displays' }
        } finally {
            Remove-Item -LiteralPath $directory -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    # Turns a display that is no longer the stream display on again.
    function Enable-FormerStreamDisplay([string]$Name) {
        Write-Step "Turning '$Name' on again, now that it is not the stream display"
        if (-not (Invoke-StreamDisplayScript $Options.InstallDirectory @('-On', '-Name', $Name))) {
            Write-Problem "Could not turn '$Name' on; turn it on in Settings > System > Display"
        }
    }

    # Leaves the displays as they have to be when no stream is running, after the option changed from
    # $Previous to $Options.StreamDisplay.
    function Update-StreamDisplay([string]$Previous, [bool]$Restarted) {
        $new = $Options.StreamDisplay
        if (-not $Previous -and -not $new) { return }
        if (Test-Path -LiteralPath (Join-Path $Options.InstallDirectory 'state\state.json')) {
            if (-not $Restarted) {
                Write-Problem 'A stream session is still recorded, so the displays are left alone. Quit App in Moonlight, then run this command again'
                # The next run can't know this name any more: it is gone from sunshine.conf.
                if ($Previous -and $Previous -ne $new) { Write-Note "Then also turn '$Previous' on in Settings > System > Display" }
                return
            }
            Write-Step 'A stream session is still recorded; restoring the normal display layout first'
            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Options.InstallDirectory 'Disconnect-VirtualDisplay.ps1') | Out-Host
        }
        if ($Previous -and $Previous -ne $new) { Enable-FormerStreamDisplay $Previous }
        if ($new) {
            Write-Step "Turning '$new' off until a stream starts"
            if (-not (Invoke-StreamDisplayScript $Options.InstallDirectory @('-Off', '-Name', $new))) {
                Write-Problem "Could not turn '$new' off; turn it off in Settings > System > Display (Disconnect this display)"
            }
        }
    }

    function Get-PrepCommand([string]$File, [string]$Extra) {
        $cmd = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f (Join-Path $Options.InstallDirectory $File)
        if ($Extra) { $cmd += ' ' + $Extra }
        return $cmd
    }

    # ----- main -----
    if ($Options.PhysicalDisplayToKeep) { $Options.KeepOnePhysicalDisplay = $true }
    if ($Options.DisablePhysicalDisplays -and $Options.KeepOnePhysicalDisplay) {
        throw '-DisablePhysicalDisplays and -KeepOnePhysicalDisplay/-PhysicalDisplayToKeep cannot be combined: choose all physical monitors off, or exactly one kept on'
    }
    if ($Options.PhysicalDisplayToKeep -match '"') {
        throw '-PhysicalDisplayToKeep cannot contain a double quote (")'
    }

    if ($Options.StreamDisplay -match '"') {
        throw '-StreamDisplay cannot contain a double quote (")'
    }
    if ($Options.StreamDisplay -like '\\.\*') {
        throw "-StreamDisplay needs a monitor ID or name, because Windows can give $($Options.StreamDisplay) to another monitor. -ListDisplays shows them"
    }

    if ($Options.ListDisplays) {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
        Show-Displays
        return
    }

    if (-not (Test-Admin)) {
        if ($Options.Elevated) { throw 'Still not running as administrator after elevation' }
        Start-ElevatedCopy
        return
    }

    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
    $confPath = Resolve-SunshineConfig
    Write-Step "Sunshine config: $confPath"
    $previousStreamDisplay = Get-InstalledStreamDisplay $confPath

    if ($Options.Uninstall) {
        $disconnect = Join-Path $Options.InstallDirectory 'Disconnect-VirtualDisplay.ps1'
        if ((Test-Path -LiteralPath (Join-Path $Options.InstallDirectory 'state\state.json')) -and (Test-Path -LiteralPath $disconnect)) {
            Write-Step 'A virtual display session is still recorded; restoring the normal display layout first'
            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $disconnect
        }
        Write-Step 'Removing the prep command from sunshine.conf'
        if (Update-SunshineConfig $confPath $null) { [void](Restart-Sunshine) }
        if ($previousStreamDisplay) { Enable-FormerStreamDisplay $previousStreamDisplay }
        foreach ($f in $scriptFiles) {
            $p = Join-Path $Options.InstallDirectory $f
            if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force }
        }
        $state = Join-Path $Options.InstallDirectory 'state'
        if (Test-Path -LiteralPath $state) { Remove-Item -LiteralPath $state -Recurse -Force }
        Write-Step "Uninstalled. Logs, scaling.json, mods.json and your own mods are kept in $($Options.InstallDirectory)"
        Write-Note 'Modes added to vdd_settings.xml are left in place (a .sunshine-backup copy of the original sits next to it).'
        return
    }

    if (-not $Options.StreamDisplay) {
        $device = @(Get-PnpDevice -Class Display -ErrorAction SilentlyContinue | Where-Object {
                (@($_.HardwareID) -contains 'Root\MttVDD') -or ($_.FriendlyName -in @('Virtual Display Driver', 'IddSampleDriver Device HDR'))
            })
        if ($device.Count -eq 0) {
            Write-Problem 'Virtual Display Driver was not found in Device Manager. Install it first: https://github.com/VirtualDrivers/Virtual-Display-Driver/releases/latest'
        } else {
            Write-Step "Found $($device[0].FriendlyName) [$($device[0].InstanceId)]"
        }
    }

    Write-Step "Downloading scripts from $rawBase to $($Options.InstallDirectory)"
    if (-not (Test-Path -LiteralPath $Options.InstallDirectory)) { New-Item -ItemType Directory -Path $Options.InstallDirectory -Force | Out-Null }
    $staging = Join-Path $Options.InstallDirectory ('.download-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $staging -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $Options.InstallDirectory 'mods') -Force | Out-Null
    try {
        foreach ($f in $scriptFiles) {
            $target = Join-Path $staging $f
            Invoke-WebRequest -UseBasicParsing -Uri "$rawBase/scripts/$f" -OutFile $target
            if ((Get-Item -LiteralPath $target).Length -eq 0) { throw "Downloaded $f is empty" }
        }
        foreach ($f in $scriptFiles) {
            Move-Item -LiteralPath (Join-Path $staging $f) -Destination (Join-Path $Options.InstallDirectory $f) -Force
            Unblock-File -LiteralPath (Join-Path $Options.InstallDirectory $f)
            Write-Note "Installed $f"
        }
        # These hold the user's settings: install the defaults once, never overwrite them.
        foreach ($f in $settingsFiles) {
            $target = Join-Path $Options.InstallDirectory $f
            if (Test-Path -LiteralPath $target) {
                Write-Note "Kept your existing $f"
            } else {
                Invoke-WebRequest -UseBasicParsing -Uri "$rawBase/scripts/$f" -OutFile (Join-Path $staging $f)
                Move-Item -LiteralPath (Join-Path $staging $f) -Destination $target
                Unblock-File -LiteralPath $target
                Write-Note "Installed default $f"
            }
        }
    } finally {
        Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue
    }

    $streamExtra = ''
    if ($Options.StreamDisplay) {
        Write-Step "Looking for the display to stream: $($Options.StreamDisplay)"
        if (-not (Invoke-StreamDisplayScript $Options.InstallDirectory @('-Find', '-Name', $Options.StreamDisplay))) {
            throw "-StreamDisplay '$($Options.StreamDisplay)' has to match exactly one connected monitor. sunshine.conf was not changed"
        }
        $streamExtra = '-StreamDisplay "{0}"' -f $Options.StreamDisplay
    }

    $extra = ''
    if ($Options.DisablePhysicalDisplays) { $extra = '-DisablePhysicalDisplays' }
    if ($Options.KeepOnePhysicalDisplay) {
        $extra = '-KeepOnePhysicalDisplay'
        if ($Options.PhysicalDisplayToKeep) { $extra += ' -PhysicalDisplayToKeep "{0}"' -f $Options.PhysicalDisplayToKeep }
    }
    $extra = "$extra $streamExtra".Trim()
    $entry = [pscustomobject][ordered]@{
        'do'       = (Get-PrepCommand 'Connect-VirtualDisplay.ps1' $extra)
        'elevated' = $true
        'undo'     = (Get-PrepCommand 'Disconnect-VirtualDisplay.ps1' $streamExtra)
    }
    Write-Step 'Adding the prep command to sunshine.conf'
    $restarted = $false
    if (Update-SunshineConfig $confPath $entry) { $restarted = Restart-Sunshine }
    Update-StreamDisplay $previousStreamDisplay $restarted

    if ($Options.StreamDisplay) {
        Write-Step "Done. Connect from any Moonlight client; the stream uses '$($Options.StreamDisplay)' in the mode closest to the client's, and it is off the rest of the time."
    } else {
        Write-Step "Done. Connect from any Moonlight client; the stream uses a virtual display in the client's own resolution and refresh rate."
    }
    Write-Note "Log file: $(Join-Path $Options.InstallDirectory 'logs\sunshine-vdd.log')"
}

# Only a real install.ps1 file can be relaunched by path; under `irm | iex` or a script block
# there is no file, so the elevated copy downloads the installer again.
$selfPath = $null
if ($MyInvocation.MyCommand.CommandType -eq 'ExternalScript' -and $MyInvocation.MyCommand.Path -and
    ((Split-Path -Leaf $MyInvocation.MyCommand.Path) -eq 'install.ps1')) {
    $selfPath = $MyInvocation.MyCommand.Path
}

$installerOptions = @{
    Uninstall               = [bool]$Uninstall
    DisablePhysicalDisplays = [bool]$DisablePhysicalDisplays
    KeepOnePhysicalDisplay  = [bool]$KeepOnePhysicalDisplay
    PhysicalDisplayToKeep   = $PhysicalDisplayToKeep
    StreamDisplay           = $StreamDisplay
    ListDisplays            = [bool]$ListDisplays
    Ref                     = $Ref
    Repository              = $Repository
    InstallDirectory        = $InstallDirectory
    SunshineConfigPath      = $SunshineConfigPath
    ServiceName             = $ServiceName
    NoServiceRestart        = [bool]$NoServiceRestart
    Elevated                = [bool]$Elevated
    ScriptPath              = $selfPath
}

try {
    Invoke-SunshineVddInstaller -Options $installerOptions
} catch {
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
}
if ($Elevated) { [void](Read-Host 'Press Enter to close this window') }
