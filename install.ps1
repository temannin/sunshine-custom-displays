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
# Without a choice option, at an interactive console, it asks what to stream and what the other
# monitors do, and offers to uninstall an existing setup. It also lists the mods in this repository's
# mods/catalog.json, and adds or removes them with each mod's own install.ps1. The user can also add
# their own mod from a .ps1 file on this PC, at their own risk.
# With -StreamDisplay, sessions use a physical display such as an HDMI dummy plug instead of a
# virtual one, and the installer turns that display off until a stream starts. -ListDisplays shows the
# values it accepts. Uninstalling, or choosing the virtual display again, turns the display on again.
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
    [switch]$Elevated,
    # Internal: set on the elevated copy when the original could not ask questions.
    [switch]$NoPrompt
)

function Invoke-SunshineVddInstaller {
    param($Options)

    $ErrorActionPreference = 'Stop'
    $scriptFiles = @('SunshineVdd.psm1', 'Connect-VirtualDisplay.ps1', 'Disconnect-VirtualDisplay.ps1', 'Watch-EscapeRecovery.ps1', 'Set-StreamDisplay.ps1')
    $settingsFiles = @('scaling.json', 'mods.json')
    $rawBase = "https://raw.githubusercontent.com/$($Options.Repository)/$($Options.Ref)"
    # Connect and undo keep their state here, whatever the install directory is.
    $stateDirectory = Join-Path $env:ProgramData 'SunshineVirtualDisplay\state'
    # A mod's name becomes a file name. Connect and undo accept the same characters.
    $modNamePattern = '^[A-Za-z0-9][A-Za-z0-9_-]*\z'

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
        if (-not (Test-CanAsk)) { $argText += '-NoPrompt' }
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

    # The choices in this project's entry in sunshine.conf, or $null without one. DoExtra and UndoExtra
    # are the other parameters of its commands, such as ones added by hand.
    function Get-InstalledChoices([string]$Path) {
        if (-not (Test-Path -LiteralPath $Path)) { return $null }
        foreach ($line in ([IO.File]::ReadAllText($Path) -split "`r?`n")) {
            if ($line -notmatch '^\s*global_prep_cmd\s*=\s*(.+)$') { continue }
            # Update-SunshineConfig reports a value that can't be parsed.
            try { $parsed = ConvertFrom-Json -InputObject $Matches[1] } catch { return $null }
            foreach ($e in @($parsed)) {
                if ($null -eq $e -or -not (Test-OurEntry $e)) { continue }
                $value = '\s+(?:"([^"]*)"|''([^'']*)''|(\S+))'
                $choices = @{ DisablePhysicalDisplays = $false; KeepOnePhysicalDisplay = $false; PhysicalDisplayToKeep = ''; StreamDisplay = '' }
                $do = "$($e.do)" -replace '^.*VirtualDisplay\.ps1"?', ''
                $undo = "$($e.undo)" -replace '^.*VirtualDisplay\.ps1"?', ''
                foreach ($name in @('PhysicalDisplayToKeep', 'StreamDisplay')) {
                    if ($do -match "-$name$value") { $choices[$name] = "$($Matches[1])$($Matches[2])$($Matches[3])" }
                    $do = $do -replace "-$name$value", ''
                    $undo = $undo -replace "-$name$value", ''
                }
                foreach ($name in @('DisablePhysicalDisplays', 'KeepOnePhysicalDisplay')) {
                    $choices[$name] = $do -match "-$name(?!\S)"
                    $do = $do -replace "-$name(?!\S)", ''
                }
                if ($choices.PhysicalDisplayToKeep) { $choices.KeepOnePhysicalDisplay = $true }
                $choices.DoExtra = $do.Trim()
                $choices.UndoExtra = $undo.Trim()
                return $choices
            }
        }
        return $null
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

    # Runs Set-StreamDisplay.ps1 -List from a temporary folder, so that listing installs nothing.
    function Invoke-DisplayList([string[]]$Arguments) {
        $directory = Join-Path ([IO.Path]::GetTempPath()) ('sunshine-displays-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
        try {
            foreach ($f in @('SunshineVdd.psm1', 'Set-StreamDisplay.ps1')) {
                Invoke-WebRequest -UseBasicParsing -Uri "$rawBase/scripts/$f" -OutFile (Join-Path $directory $f)
            }
            & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $directory 'Set-StreamDisplay.ps1') -List @Arguments
        } finally {
            Remove-Item -LiteralPath $directory -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    # The connected monitors, or none if they can't be listed.
    function Get-ConnectedMonitors {
        $output = @(Invoke-DisplayList @('-Json'))
        $json = @($output | Where-Object { "$_".StartsWith('[') })
        if ($LASTEXITCODE -ne 0 -or $json.Count -eq 0) {
            foreach ($line in $output) { Write-Host $line }
            return
        }
        $monitors = ConvertFrom-Json -InputObject $json[-1]
        return $monitors
    }

    function Test-VirtualDisplayDriver {
        $device = @(Get-PnpDevice -Class Display -ErrorAction SilentlyContinue | Where-Object {
                (@($_.HardwareID) -contains 'Root\MttVDD') -or ($_.FriendlyName -in @('Virtual Display Driver', 'IddSampleDriver Device HDR'))
            })
        if ($device.Count -eq 0) {
            Write-Problem 'Virtual Display Driver was not found in Device Manager. Install it first: https://github.com/VirtualDrivers/Virtual-Display-Driver/releases/latest'
        } else {
            Write-Step "Found $($device[0].FriendlyName) [$($device[0].InstanceId)]"
        }
    }

    function Test-CanAsk {
        if ($Options.NoPrompt -or -not [Environment]::UserInteractive -or [Console]::IsInputRedirected) { return $false }
        return (@([Environment]::GetCommandLineArgs() | Where-Object { $_ -match '^[-/]noni' }).Count -eq 0)
    }

    # Asks a numbered question and returns the index of the chosen answer.
    function Read-Choice([string]$Question, [string[]]$Choices, [int]$Default = 0) {
        Write-Host ''
        Write-Host $Question
        for ($i = 0; $i -lt $Choices.Count; $i++) {
            $mark = ''
            if ($i -eq $Default) { $mark = ' (default)' }
            Write-Host "  $($i + 1). $($Choices[$i])$mark"
        }
        while ($true) {
            $answer = "$(Read-Host "Enter 1-$($Choices.Count), or press Enter for $($Default + 1)")".Trim()
            if (-not $answer) { return $Default }
            $number = 0
            if ([int]::TryParse($answer, [ref]$number) -and $number -ge 1 -and $number -le $Choices.Count) { return ($number - 1) }
            Write-Host "'$answer' is not one of the choices"
        }
    }

    function Test-MonitorMatch($Monitor, [string]$Value) {
        foreach ($v in @($Monitor.MonitorId, $Monitor.Name, $Monitor.Target)) {
            if ($v -eq $Value -or $v -like $Value) { return $true }
        }
        return $false
    }

    # The value that names just this monitor: its ID, or its device path when another one has the same ID.
    function Get-MonitorValue($Monitor, [object[]]$Monitors) {
        if (-not $Monitor.MonitorId -or @($Monitors | Where-Object { $_.MonitorId -eq $Monitor.MonitorId }).Count -gt 1) { return $Monitor.Target }
        return $Monitor.MonitorId
    }

    # Puts the answers into $Options, as if they had been given as parameters. Returns $false when the
    # user declines the summary.
    function Read-Choices($Installed) {
        if ($Installed) {
            $task = Read-Choice 'This is already set up. What do you want to do?' @('Change settings or update', 'Uninstall', 'Add or remove mods')
            if ($task -eq 1) {
                $Options.Uninstall = $true
                return ((Read-Choice 'Uninstall and remove the prep command from Sunshine?' @('Yes', 'No, change nothing')) -eq 0)
            }
            if ($task -eq 2) {
                $Options.ModsOnly = $true
                return $true
            }
        }
        $current = $Installed
        if (-not $current) { $current = @{ DisablePhysicalDisplays = $false; KeepOnePhysicalDisplay = $false; PhysicalDisplayToKeep = ''; StreamDisplay = '' } }

        $monitors = @(Get-ConnectedMonitors)
        if ($monitors.Count -eq 0) { Write-Problem 'The monitors cannot be listed (run this at the PC, not through Remote Desktop, to pick one)' }

        $labels = @('A virtual display in the client''s own resolution')
        $values = @('')
        $default = 0
        $installedStream = $current.StreamDisplay
        $matching = @()
        if ($installedStream) { $matching = @($monitors | Where-Object { Test-MonitorMatch $_ $installedStream }) }
        foreach ($m in $monitors) {
            $value = Get-MonitorValue $m $monitors
            if ($matching.Count -gt 0 -and $m.Target -eq $matching[0].Target) {
                $default = $values.Count
                if ($matching.Count -eq 1) { $value = $installedStream }
            }
            $labels += "$($m.Name) (monitor ID $($m.MonitorId), $($m.State))"
            $values += $value
        }
        $unmatched = $installedStream -and $matching.Count -eq 0
        if ($unmatched) {
            $reason = 'is not connected now'
            $warning = 'is not connected; streams fail until it is plugged in'
            if ($monitors.Count -eq 0) {
                $reason = 'could not be checked'
                $warning = 'could not be checked; streams fail if it is not connected'
            }
            $default = $values.Count
            $labels += "Keep '$installedStream', which $reason"
            $values += $installedStream
        }
        Write-Host ''
        Write-Host 'A monitor you choose here, such as an HDMI dummy plug, is turned off whenever no stream is running.'
        $picked = Read-Choice 'What should be streamed?' $labels $default
        $Options.StreamDisplay = $values[$picked]
        $streamText = $labels[$picked]
        if ($unmatched -and $picked -eq ($values.Count - 1)) { $Options.StreamDisplayWarning = "'$installedStream' $warning" }
        if (-not $Options.StreamDisplay) { Test-VirtualDisplayDriver }

        $default = 0
        if ($current.KeepOnePhysicalDisplay) { $default = 1 }
        if ($current.DisablePhysicalDisplays) { $default = 2 }
        $mode = Read-Choice 'What should the other monitors do while streaming?' @('All stay on', 'One stays on',
            'All turn off (press Esc three times at the PC to get them back)') $default
        $Options.KeepOnePhysicalDisplay = $mode -eq 1
        $Options.DisablePhysicalDisplays = $mode -eq 2
        $othersText = @('all stay on', 'one stays on', 'all turn off')[$mode]

        if ($mode -eq 1) {
            $others = @($monitors)
            $streamed = $null
            if ($Options.StreamDisplay) {
                $streamed = @($monitors | Where-Object { Test-MonitorMatch $_ $Options.StreamDisplay }) | Select-Object -First 1
                if ($streamed) { $others = @($monitors | Where-Object { $_.Target -ne $streamed.Target }) }
            }
            $keepLabels = @('The least demanding one')
            $keepValues = @('')
            $default = 0
            $installedKeep = $current.PhysicalDisplayToKeep
            foreach ($m in $others) {
                $value = Get-MonitorValue $m $monitors
                if ($default -eq 0 -and $installedKeep -and (Test-MonitorMatch $m $installedKeep)) {
                    $default = $keepValues.Count
                    $value = $installedKeep
                }
                $keepLabels += "$($m.Name) (monitor ID $($m.MonitorId), $($m.State))"
                $keepValues += $value
            }
            if ($default -eq 0 -and $installedKeep -and $installedKeep -ne $Options.StreamDisplay -and
                -not ($streamed -and (Test-MonitorMatch $streamed $installedKeep))) {
                $default = $keepValues.Count
                $keepLabels += "Keep the current setting '$installedKeep' (no monitor listed here matches it)"
                $keepValues += $installedKeep
            }
            $picked = Read-Choice 'Which monitor stays on?' $keepLabels $default
            $Options.PhysicalDisplayToKeep = $keepValues[$picked]
            $othersText = "one stays on: $($keepLabels[$picked])"
        }

        Write-Host ''
        Write-Host 'Summary'
        Write-Host "  Streamed:       $streamText"
        Write-Host "  Other monitors: $othersText"
        if ($Installed) {
            $Options.DoExtra = $Installed.DoExtra
            $Options.UndoExtra = $Installed.UndoExtra
            if ($Options.DoExtra) { Write-Host "  Also kept on the do command:   $($Options.DoExtra)" }
            if ($Options.UndoExtra) { Write-Host "  Also kept on the undo command: $($Options.UndoExtra)" }
        }
        return ((Read-Choice 'Apply these settings? Sunshine restarts if they changed.' @('Yes', 'No, change nothing')) -eq 0)
    }

    # Returns the text of a file in the repository and ref this installer downloads from.
    function Get-RepositoryText([string]$Path) {
        $response = Invoke-WebRequest -UseBasicParsing -TimeoutSec 30 -Uri "$rawBase/$Path"
        $text = "$($response.Content)".TrimStart([char]0xFEFF)
        if (-not $text.Trim()) { throw "Downloaded $Path is empty" }
        return $text
    }

    # The mods in mods/catalog.json. Entries that can't be used are reported and left out.
    function Get-ModCatalog {
        $text = Get-RepositoryText 'mods/catalog.json'
        try { $catalog = ConvertFrom-Json -InputObject $text } catch { throw 'mods/catalog.json is not valid JSON' }
        if ($catalog -isnot [System.Management.Automation.PSCustomObject] -or $catalog.mods -isnot [array]) {
            throw 'mods/catalog.json has no list of mods'
        }
        $seen = @()
        foreach ($mod in $catalog.mods) {
            # Both names become part of a path, so they can't lead out of the mods folder.
            $valid = $null -ne $mod
            foreach ($name in @('name', 'folder')) { if ("$($mod.$name)" -notmatch $modNamePattern) { $valid = $false } }
            foreach ($name in @('title', 'description')) { if ($mod.$name -isnot [string] -or -not $mod.$name.Trim()) { $valid = $false } }
            if (-not $valid -or $seen -contains $mod.name) {
                Write-Problem "Skipped an invalid or repeated entry in mods/catalog.json: '$($mod.name)'"
                continue
            }
            $seen += $mod.name
            $mod
        }
    }

    function Get-ModScriptPath([string]$Name) { return (Join-Path $Options.InstallDirectory "mods\$Name.ps1") }

    # mods.json as an object, which is empty when there is no such file.
    function Read-ModsConfig {
        $path = Join-Path $Options.InstallDirectory 'mods.json'
        $text = ''
        if (Test-Path -LiteralPath $path) { $text = [IO.File]::ReadAllText($path) }
        if (-not $text.Trim()) { return [pscustomobject]@{} }
        try { $config = ConvertFrom-Json -InputObject $text } catch { throw "$path is not valid JSON; fix it by hand first" }
        if ($config -isnot [System.Management.Automation.PSCustomObject]) { throw "$path is not a JSON object; fix it by hand first" }
        return $config
    }

    # Whether a mod is 'on', 'off' (its script is there but mods.json doesn't enable it) or 'not installed'.
    function Get-ModState([string]$Name) {
        $entry = (Read-ModsConfig).PSObject.Properties[$Name]
        if (-not (Test-Path -LiteralPath (Get-ModScriptPath $Name))) { return 'not installed' }
        if ($entry -and $entry.Value.enabled -eq $true) { return 'on' }
        return 'off'
    }

    function Test-ModSupport([string]$Title) {
        $module = Join-Path $Options.InstallDirectory 'SunshineVdd.psm1'
        if ((Test-Path -LiteralPath $module) -and [IO.File]::ReadAllText($module) -match 'function Invoke-VddMods\b') { return $true }
        Write-Problem "The installed scripts cannot run mods. Choose 'Change settings or update' first, then add $Title"
        return $false
    }

    # Runs a mod's own install.ps1 as a script block, like its one-line command does.
    function Invoke-ModInstaller($Mod, [bool]$Remove) {
        if (-not $Remove -and -not (Test-ModSupport $Mod.title)) { return }
        $parameters = @{
            Uninstall          = $Remove
            InstallDirectory   = $Options.InstallDirectory
            SunshineConfigPath = $confPath
            ServiceName        = $Options.ServiceName
            NoServiceRestart   = $Options.NoServiceRestart
            Ref                = $Options.Ref
            Repository         = $Options.Repository
        }
        $expected = 'on'
        if ($Remove) { $expected = 'not installed' }
        try {
            $modInstaller = [scriptblock]::Create((Get-RepositoryText "mods/$($Mod.folder)/install.ps1"))
            & $modInstaller @parameters | Out-Host
        } catch {
            Write-Problem "The installer of $($Mod.title) failed: $($_.Exception.Message)"
        }
        # A mod's installer only prints its errors, so check what it did.
        $state = Get-ModState $Mod.name
        if ($state -ne $expected) { Write-Problem "$($Mod.title) should be $expected now, but is $state. See the messages above" }
    }

    # The names of the user's own mods: "custom" in mods.json marks the ones added here, so that scripts
    # put in the mods folder by hand are left alone.
    function Get-CustomMods {
        foreach ($property in (Read-ModsConfig).PSObject.Properties) {
            if ($property.Name -match $modNamePattern -and $property.Value.custom -eq $true -and
                (Test-Path -LiteralPath (Get-ModScriptPath $property.Name))) { $property.Name }
        }
    }

    # Sets "enabled" and the "custom" mark of the user's own mod in mods.json, and keeps everything else.
    function Set-CustomMod([string]$Name, [bool]$Enabled, [bool]$Custom) {
        $path = Join-Path $Options.InstallDirectory 'mods.json'
        $config = Read-ModsConfig
        $property = $config.PSObject.Properties[$Name]
        if ($property -and $null -ne $property.Value) {
            $entry = $property.Value
            if ($entry -isnot [System.Management.Automation.PSCustomObject]) { throw "The $Name entry in $path is not a JSON object; fix it by hand first" }
        } else {
            $entry = [pscustomobject][ordered]@{ enabled = $false; apps = @() }
            Add-Member -InputObject $config -NotePropertyName $Name -NotePropertyValue $entry -Force
        }
        Add-Member -InputObject $entry -NotePropertyName 'enabled' -NotePropertyValue $Enabled -Force
        if ($Custom) { Add-Member -InputObject $entry -NotePropertyName 'custom' -NotePropertyValue $true -Force } else { $entry.PSObject.Properties.Remove('custom') }
        $json = (ConvertTo-Json -InputObject $config -Depth 20) + [Environment]::NewLine
        if (Test-Path -LiteralPath $path) {
            $backup = '{0}.bak-{1}' -f $path, (Get-Date -Format 'yyyyMMdd-HHmmss')
            Copy-Item -LiteralPath $path -Destination $backup
            Write-Note "Backed up mods.json to $backup"
        }
        [IO.File]::WriteAllText($path, $json, (New-Object System.Text.UTF8Encoding($false)))
        Write-Note "Updated $path"
    }

    # Why the file can't be added as the user's own mod, or '' when it can.
    function Get-CustomModProblem([string]$Path, [string[]]$CatalogNames) {
        $local = 'Give the full path of a file on this PC. Web addresses and network folders are not accepted'
        try {
            if (-not [IO.Path]::IsPathRooted($Path)) { return $local }
            $full = [IO.Path]::GetFullPath($Path)
            if ($Path -match '^[\\/]{2}' -or $full -match '^[\\/]{2}') { return $local }
            if ((New-Object IO.DriveInfo ([IO.Path]::GetPathRoot($full))).DriveType -eq [IO.DriveType]::Network) { return $local }
        } catch { return $local }
        if ([IO.Path]::GetExtension($full) -ne '.ps1') { return "$full is not a .ps1 file" }
        if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { return "$full was not found" }
        $name = [IO.Path]::GetFileNameWithoutExtension($full)
        if ($name -notmatch $modNamePattern -or $name -match '^(con|prn|aux|nul|com\d|lpt\d)\z') {
            return "'$name' cannot be used as a mod name. Rename the file: letters, digits, - and _ only, starting with a letter or digit"
        }
        if ($CatalogNames -contains $name) { return "'$name' is the name of a mod in the list. Rename your file" }
        $target = Get-ModScriptPath $name
        if (Test-Path -LiteralPath $target) { return "$target already exists. Rename your file, or remove that mod first" }
        return ''
    }

    # Asks for a script on this PC and adds it as the user's own mod.
    function Add-CustomMod([string[]]$CatalogNames) {
        if (-not (Test-ModSupport 'your own')) { return }
        Write-Host ''
        Write-Host 'Your own mod is a PowerShell script on this PC. The Mods section of the README says what it has to do.'
        # "Copy as path" in Explorer puts quotes around the path.
        $path = "$(Read-Host 'Full path of the .ps1 file, or press Enter to go back')".Trim().Trim('"')
        if (-not $path) { return }
        $problem = Get-CustomModProblem $path $CatalogNames
        if ($problem) {
            Write-Problem $problem
            return
        }
        $source = [IO.Path]::GetFullPath($path)
        $name = [IO.Path]::GetFileNameWithoutExtension($source)
        Write-Host ''
        Write-Problem "$source will run as administrator every time a stream starts and ends"
        Write-Note 'Custom mods are not reviewed or supported by this project, which takes no responsibility for them.'
        Write-Note 'You use them at your own risk. Only add a script you wrote or have read and trust.'
        if ((Read-Choice "Add '$name' at your own risk?" @('Yes, add it and turn it on', 'No') 1) -ne 0) { return }

        $target = Get-ModScriptPath $name
        New-Item -ItemType Directory -Path (Split-Path -Parent $target) -Force | Out-Null
        [IO.File]::Copy($source, $target, $false)
        try {
            Unblock-File -LiteralPath $target
            Set-CustomMod $name $true $true
        } catch {
            Remove-Item -LiteralPath $target -Force
            throw
        }
        Write-Step "Added your own mod '$name' and turned it on"
        Write-Note "It is a copy: after changing $source, remove the mod and add it again."
        Write-Note 'It runs for every app unless its "apps" list in mods.json names some.'
    }

    # Lists the mods and adds or removes the ones the user picks. A problem here never affects the
    # rest of the setup.
    function Read-Mods {
        try {
            $catalog = @()
            $catalogRead = $false
            try {
                $catalog = @(Get-ModCatalog)
                $catalogRead = $true
            } catch {
                Write-Problem "The list of mods cannot be read, so none can be added now: $($_.Exception.Message)"
            }
            while ($true) {
                $custom = @(Get-CustomMods)
                # The user's own mod hides one of the same name that was added to the catalog later.
                $mods = @($catalog | Where-Object { $custom -notcontains $_.name })
                $mods += @($custom | ForEach-Object { [pscustomobject]@{ name = $_; title = $_; description = 'Your own script, not supported by this project' } })
                # Without the catalog, a new mod's name can't be checked against it.
                if (-not $catalogRead -and $mods.Count -eq 0) { return }
                $states = @($mods | ForEach-Object { Get-ModState $_.name })
                $labels = @()
                for ($i = 0; $i -lt $mods.Count; $i++) {
                    $mark = ''
                    if ($custom -contains $mods[$i].name) { $mark = ', custom' }
                    $labels += "$($mods[$i].title) [$($states[$i])$mark]: $($mods[$i].description)"
                }
                if ($catalogRead) { $labels += 'Add your own mod from a .ps1 file on this PC' }
                $labels += 'None, finish'
                Write-Host ''
                Write-Host 'Mods are optional scripts that run when a stream starts and ends.'
                $picked = Read-Choice 'Which mod do you want to add or remove?' $labels ($labels.Count - 1)
                if ($picked -eq $labels.Count - 1) { return }
                if ($picked -eq $mods.Count) {
                    Add-CustomMod @($catalog | ForEach-Object { $_.name })
                    continue
                }

                $mod = $mods[$picked]
                $isCustom = $custom -contains $mod.name
                $actions = @('Add it')
                if ($states[$picked] -eq 'on') { $actions = @('Remove it', $(if ($isCustom) { 'Turn it off' } else { 'Reinstall it' })) }
                if ($states[$picked] -eq 'off') { $actions = @('Turn it on', 'Remove it') }
                $actions += 'Go back'
                $default = 0
                $question = "$($mod.title): what do you want to do?"
                Write-Host ''
                if (-not $isCustom) {
                    Write-Host "About this mod: https://github.com/$($Options.Repository)/blob/$($Options.Ref)/mods/$($mod.folder)/README.md"
                    $question += ' Sunshine may restart, which ends a running stream.'
                }
                if (Test-Path -LiteralPath (Join-Path $stateDirectory "mods\$($mod.name).json")) {
                    Write-Problem 'A stream is still using this mod. Quit App in Moonlight first, or what the mod changed may not be put back'
                    $default = $actions.Count - 1
                }
                $action = $actions[(Read-Choice $question $actions $default)]
                if ($action -eq 'Go back') { continue }
                if (-not $isCustom) {
                    Invoke-ModInstaller $mod ($action -eq 'Remove it')
                } elseif ($action -eq 'Remove it') {
                    Set-CustomMod $mod.name $false $false
                    Remove-Item -LiteralPath (Get-ModScriptPath $mod.name) -Force
                    Write-Step "Removed your own mod '$($mod.name)'. Its settings in mods.json are kept"
                } elseif ($action -eq 'Turn it off' -or (Test-ModSupport $mod.title)) {
                    Set-CustomMod $mod.name ($action -eq 'Turn it on') $true
                }
            }
        } catch {
            Write-Problem "Mods cannot be added or removed now: $($_.Exception.Message)"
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
        if (Test-Path -LiteralPath (Join-Path $stateDirectory 'state.json')) {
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
        if ($new -and -not $Options.StreamDisplayWarning) {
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
        Invoke-DisplayList | Out-Host
        if ($LASTEXITCODE -ne 0) { throw 'Could not list the displays' }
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
    $installed = Get-InstalledChoices $confPath
    $previousStreamDisplay = ''
    if ($installed) { $previousStreamDisplay = $installed.StreamDisplay }

    $ask = -not ($Options.Uninstall -or $Options.DisablePhysicalDisplays -or $Options.KeepOnePhysicalDisplay -or $Options.StreamDisplay) -and (Test-CanAsk)
    if ($ask -and -not (Read-Choices $installed)) {
        Write-Step 'Nothing was changed'
        return
    }
    if ($Options.ModsOnly) {
        Read-Mods
        return
    }

    if ($Options.Uninstall) {
        $disconnect = Join-Path $Options.InstallDirectory 'Disconnect-VirtualDisplay.ps1'
        if ((Test-Path -LiteralPath (Join-Path $stateDirectory 'state.json')) -and (Test-Path -LiteralPath $disconnect)) {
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
        if (Test-Path -LiteralPath $stateDirectory) { Remove-Item -LiteralPath $stateDirectory -Recurse -Force }
        Write-Step "Uninstalled. Logs, scaling.json, mods.json and your own mods are kept in $($Options.InstallDirectory)"
        Write-Note 'Modes added to vdd_settings.xml are left in place (a .sunshine-backup copy of the original sits next to it).'
        return
    }

    if (-not $ask -and -not $Options.StreamDisplay) { Test-VirtualDisplayDriver }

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
        if ($Options.StreamDisplayWarning) {
            Write-Problem $Options.StreamDisplayWarning
        } elseif (-not (Invoke-StreamDisplayScript $Options.InstallDirectory @('-Find', '-Name', $Options.StreamDisplay))) {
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
    $extra = (@($extra, $streamExtra, $Options.DoExtra) | Where-Object { $_ }) -join ' '
    $undoExtra = (@($streamExtra, $Options.UndoExtra) | Where-Object { $_ }) -join ' '
    $entry = [pscustomobject][ordered]@{
        'do'       = (Get-PrepCommand 'Connect-VirtualDisplay.ps1' $extra)
        'elevated' = $true
        'undo'     = (Get-PrepCommand 'Disconnect-VirtualDisplay.ps1' $undoExtra)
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
    if ($ask) { Read-Mods }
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
    NoPrompt                = [bool]$NoPrompt
    ScriptPath              = $selfPath
}

try {
    Invoke-SunshineVddInstaller -Options $installerOptions
} catch {
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
}
if ($Elevated) { [void](Read-Host 'Press Enter to close this window') }
