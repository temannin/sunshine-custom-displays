# mods/runelite/install.ps1 - set up the RuneLite Stretched Mode mod: one command, nothing else to do.
#
#   Install:    irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/mods/runelite/install.ps1 | iex
#   Options:    & ([scriptblock]::Create((irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/mods/runelite/install.ps1))) -JagexLauncherPath 'D:\Jagex Launcher\JagexLauncher.exe'
#   Uninstall:  & ([scriptblock]::Create((irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/mods/runelite/install.ps1))) -Uninstall
#
# What it does:
#   1. Relaunches itself elevated if needed (one UAC prompt).
#   2. Downloads the mod script into %ProgramData%\SunshineVirtualDisplay\mods.
#   3. Turns the runelite-stretched-mode mod on in mods.json (only its "enabled" flag; the rest of
#      your settings are kept).
#   4. Adds an app named RuneLite to Sunshine's apps.json that starts the Jagex Launcher as a
#      detached command. apps.json is backed up first and your other apps are kept.
#   5. Restarts the Sunshine service only if apps.json changed.
# Rerunning updates the app and mod in place. -Uninstall removes the app this script added, turns
# the mod off and deletes the mod script.
#
# This only sets up the mod. The display scripts come from the main install.ps1 in the repository root.
# The file is meant to run through Invoke-Expression, so it never calls `exit` (that would close
# the caller's shell) and does not rely on $PSScriptRoot.

param(
    [switch]$Uninstall,
    # Full path of JagexLauncher.exe. Default: detected, else the standard install path.
    [string]$JagexLauncherPath,
    # Default: the file_apps setting in sunshine.conf, else apps.json beside sunshine.conf.
    [string]$SunshineAppsPath,
    # Default: derived from the SunshineService install path, else %ProgramFiles%\Sunshine\config\sunshine.conf.
    [string]$SunshineConfigPath,
    [string]$ServiceName = 'SunshineService',
    [switch]$NoServiceRestart,
    # Where the main installer put the scripts.
    [string]$InstallDirectory = (Join-Path $env:ProgramData 'SunshineVirtualDisplay'),
    # Branch, tag, or commit to download the mod from.
    [string]$Ref = 'main',
    [string]$Repository = 'temannin/sunshine-custom-displays',
    # Internal: set when the script relaunched itself elevated.
    [switch]$Elevated
)

function Invoke-RuneLiteModInstaller {
    param($Options)

    $ErrorActionPreference = 'Stop'
    $modScript = 'runelite-stretched-mode.ps1'
    $runeLiteAppName = 'RuneLite'
    $runeLiteLaunchArgument = '--launch=osrs_runelite'
    $runeLiteModName = 'runelite-stretched-mode'
    $defaultJagexLauncher = 'C:\Program Files (x86)\Jagex Launcher\JagexLauncher.exe'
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
        if ($Options.JagexLauncherPath) { $argText += '-JagexLauncherPath ' + (ConvertTo-PsLiteral $Options.JagexLauncherPath) }
        if ($Options.SunshineAppsPath) { $argText += '-SunshineAppsPath ' + (ConvertTo-PsLiteral $Options.SunshineAppsPath) }
        if ($Options.SunshineConfigPath) { $argText += '-SunshineConfigPath ' + (ConvertTo-PsLiteral $Options.SunshineConfigPath) }
        if ($Options.NoServiceRestart) { $argText += '-NoServiceRestart' }
        $argText += '-ServiceName ' + (ConvertTo-PsLiteral $Options.ServiceName)
        $argText += '-InstallDirectory ' + (ConvertTo-PsLiteral $Options.InstallDirectory)
        $argText += '-Ref ' + (ConvertTo-PsLiteral $Options.Ref)
        $argText += '-Repository ' + (ConvertTo-PsLiteral $Options.Repository)

        if ($Options.ScriptPath) {
            $invoke = '& ' + (ConvertTo-PsLiteral $Options.ScriptPath)
        } else {
            # Piped through iex: there is no file to relaunch, so download this installer again.
            $invoke = '[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072; ' +
            '& ([scriptblock]::Create((Invoke-RestMethod -UseBasicParsing ' + (ConvertTo-PsLiteral "$rawBase/mods/runelite/install.ps1") + ')))'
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

    # Sunshine's apps file: the file_apps setting in sunshine.conf (relative to the config folder),
    # else apps.json beside sunshine.conf.
    function Resolve-SunshineApps([string]$ConfPath) {
        if ($Options.SunshineAppsPath) { return $Options.SunshineAppsPath }
        $name = 'apps.json'
        if (Test-Path -LiteralPath $ConfPath) {
            foreach ($line in [IO.File]::ReadAllLines($ConfPath)) {
                if ($line -match '^\s*file_apps\s*=\s*(.+?)\s*$') { $name = $Matches[1].Trim('"') }
            }
        }
        if ([IO.Path]::IsPathRooted($name)) { return $name }
        return (Join-Path (Split-Path -Parent $ConfPath) $name)
    }

    # Returns the path of JagexLauncher.exe, or $null when it can't be found.
    function Find-JagexLauncher {
        $candidates = New-Object System.Collections.Generic.List[string]
        $uninstallKeys = @(
            'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
            'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall',
            'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall')
        foreach ($key in $uninstallKeys) {
            foreach ($item in @(Get-ChildItem -LiteralPath $key -ErrorAction SilentlyContinue)) {
                $props = Get-ItemProperty -LiteralPath $item.PSPath -ErrorAction SilentlyContinue
                if ($props -and ("$($props.DisplayName)" -like 'Jagex Launcher*') -and $props.InstallLocation) {
                    $candidates.Add((Join-Path ([string]$props.InstallLocation).Trim('"') 'JagexLauncher.exe'))
                }
            }
        }
        $programRoots = @(${env:ProgramFiles(x86)}, $env:ProgramFiles)
        if ($env:LOCALAPPDATA) { $programRoots += (Join-Path $env:LOCALAPPDATA 'Programs') }
        foreach ($root in $programRoots) {
            if ($root) { $candidates.Add((Join-Path $root 'Jagex Launcher\JagexLauncher.exe')) }
        }
        foreach ($c in $candidates) { if (Test-Path -LiteralPath $c -PathType Leaf) { return $c } }
        return $null
    }

    # Returns the parsed JSON object, or $null for a missing or empty file.
    function Read-JsonObject([string]$Path, [string]$Label) {
        if (-not (Test-Path -LiteralPath $Path)) { return $null }
        $text = [IO.File]::ReadAllText($Path)
        if ($text.Trim().Length -eq 0) { return $null }
        try { $data = ConvertFrom-Json -InputObject $text } catch {
            throw "Could not parse $Label ($Path) as JSON; fix it by hand first: $($_.Exception.Message)"
        }
        if ($data -isnot [System.Management.Automation.PSCustomObject]) {
            throw "$Label ($Path) is not a JSON object; fix it by hand first"
        }
        return $data
    }

    # Backs up an existing file as <name>.bak-<timestamp>, then writes BOM-less UTF-8 JSON.
    function Save-JsonFile([string]$Path, $Data, [string]$Label) {
        $json = (ConvertTo-Json -InputObject $Data -Depth 20) + [Environment]::NewLine
        $directory = Split-Path -Parent $Path
        if ($directory -and -not (Test-Path -LiteralPath $directory)) { New-Item -ItemType Directory -Path $directory -Force | Out-Null }
        if (Test-Path -LiteralPath $Path) {
            $backup = '{0}.bak-{1}' -f $Path, (Get-Date -Format 'yyyyMMdd-HHmmss')
            Copy-Item -LiteralPath $Path -Destination $backup
            Write-Note "Backed up $Label to $backup"
        }
        [IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($false)))
        Write-Note "Updated $Path"
    }

    function Get-RuneLiteDetachedCommand([string]$Launcher) { return ('"{0}" {1}' -f $Launcher, $runeLiteLaunchArgument) }

    # The entry this installer adds: no command, only the detached Jagex Launcher command.
    function Test-RuneLiteApp($App) {
        if ("$($App.cmd)" -ne '') { return $false }
        $detached = $App.PSObject.Properties['detached']
        if (-not $detached -or $null -eq $detached.Value) { return $false }
        foreach ($d in @($detached.Value)) { if ("$d" -like "*$runeLiteLaunchArgument*") { return $true } }
        return $false
    }

    # Adds or updates the RuneLite app in Sunshine's apps file ($Launcher = path of JagexLauncher.exe),
    # or with a $null $Launcher removes the app this installer added. Only apps named RuneLite are
    # touched, and every other property of an existing RuneLite app is kept. Returns $true when the
    # file was changed (it is backed up first).
    function Update-SunshineApps([string]$Path, [string]$Launcher) {
        $remove = -not $Launcher
        $root = Read-JsonObject $Path 'the Sunshine apps file'
        if (-not $root) {
            if ($remove) { Write-Note "No apps file at $Path; nothing to remove"; return $false }
            $root = [pscustomobject][ordered]@{ env = [pscustomobject]@{}; apps = @() }
        }
        $apps = New-Object System.Collections.ArrayList
        $appsProperty = $root.PSObject.Properties['apps']
        if ($appsProperty -and $null -ne $appsProperty.Value) {
            foreach ($a in @($appsProperty.Value)) { if ($null -ne $a) { [void]$apps.Add($a) } }
        }
        $found = New-Object System.Collections.ArrayList
        for ($i = 0; $i -lt $apps.Count; $i++) {
            if ("$($apps[$i].name)" -eq $runeLiteAppName) { [void]$found.Add($i) }
        }

        if ($remove) {
            $ours = @($found | Where-Object { Test-RuneLiteApp $apps[$_] } | Sort-Object -Descending)
            if ($ours.Count -eq 0) {
                if ($found.Count -gt 0) { Write-Note "Left the app named $runeLiteAppName in Sunshine alone; this installer did not add it" }
                else { Write-Note "No $runeLiteAppName app from this installer in $Path" }
                return $false
            }
            foreach ($i in $ours) { $apps.RemoveAt($i) }
            Write-Note "Removing the $runeLiteAppName app"
        } else {
            $command = Get-RuneLiteDetachedCommand $Launcher
            if ($found.Count -eq 0) {
                [void]$apps.Add([pscustomobject][ordered]@{ name = $runeLiteAppName; cmd = ''; detached = @($command) })
                Write-Note "Adding the $runeLiteAppName app"
            } else {
                if ($found.Count -gt 1) { Write-Problem "Sunshine has $($found.Count) apps named $runeLiteAppName; only the first one is updated" }
                $app = $apps[$found[0]]
                $current = New-Object System.Collections.ArrayList
                $detached = $app.PSObject.Properties['detached']
                if ($detached -and $null -ne $detached.Value) { foreach ($d in @($detached.Value)) { [void]$current.Add("$d") } }
                if (("$($app.cmd)" -eq '') -and ($current.Count -eq 1) -and ($current[0] -ceq $command)) {
                    Write-Note "The $runeLiteAppName app in Sunshine is already up to date"
                    return $false
                }
                Add-Member -InputObject $app -NotePropertyName 'cmd' -NotePropertyValue '' -Force
                Add-Member -InputObject $app -NotePropertyName 'detached' -NotePropertyValue @($command) -Force
                Write-Note "Updating the existing $runeLiteAppName app"
            }
        }
        Add-Member -InputObject $root -NotePropertyName 'apps' -NotePropertyValue $apps -Force
        Save-JsonFile $Path $root 'the Sunshine apps file'
        return $true
    }

    # Sets "enabled" for the runelite-stretched-mode mod in mods.json and nothing else, except that a
    # missing entry is added with the default settings. Returns $true when the file was changed.
    function Update-ModsConfig([string]$Path, [bool]$Enable) {
        $root = Read-JsonObject $Path 'mods.json'
        if (-not $root) {
            if (-not $Enable) { return $false }
            $root = [pscustomobject]@{}
        }
        $property = $root.PSObject.Properties[$runeLiteModName]
        $entry = $null
        if ($property -and $null -ne $property.Value) {
            if ($property.Value -isnot [System.Management.Automation.PSCustomObject]) {
                throw "The $runeLiteModName entry in $Path is not a JSON object; fix it by hand first"
            }
            $entry = $property.Value
        }
        if (-not $entry) {
            if (-not $Enable) { return $false }
            $entry = [pscustomobject][ordered]@{ enabled = $false; apps = @($runeLiteAppName); profile = ''; runeliteDirectory = '' }
            Add-Member -InputObject $root -NotePropertyName $runeLiteModName -NotePropertyValue $entry -Force
        }
        if ($Enable) {
            $listed = @($entry.apps | Where-Object { $_ })
            if ($listed.Count -gt 0 -and @($listed | Where-Object { "$_" -eq $runeLiteAppName }).Count -eq 0) {
                Write-Problem "mods.json limits $runeLiteModName to: $($listed -join ', '). Add $runeLiteAppName to its apps list, or the mod won't run for the RuneLite app"
            }
        }
        if (($entry.enabled -eq $true) -eq $Enable) {
            Write-Note "$runeLiteModName is already $(if ($Enable) { 'on' } else { 'off' }) in mods.json"
            return $false
        }
        Add-Member -InputObject $entry -NotePropertyName 'enabled' -NotePropertyValue $Enable -Force
        Save-JsonFile $Path $root 'mods.json'
        return $true
    }

    function Restart-Sunshine {
        if ($Options.NoServiceRestart) {
            Write-Problem 'Skipping the Sunshine restart (-NoServiceRestart); restart Sunshine yourself to apply the change'
            return
        }
        $svc = Get-Service -Name $Options.ServiceName -ErrorAction SilentlyContinue
        if (-not $svc) {
            Write-Problem "Service $($Options.ServiceName) not found; restart Sunshine yourself to apply the change"
            return
        }
        if ($svc.Status -eq 'Running') {
            Write-Step "Restarting $($Options.ServiceName) (active streams will disconnect)"
            Restart-Service -Name $Options.ServiceName -Force
        } else {
            Write-Step "Starting $($Options.ServiceName)"
            Start-Service -Name $Options.ServiceName
        }
    }

    # Downloads the mod script into the install directory's mods folder (replacing an older copy).
    function Install-ModScript {
        $modsDirectory = Join-Path $Options.InstallDirectory 'mods'
        New-Item -ItemType Directory -Path $modsDirectory -Force | Out-Null
        $staging = Join-Path $Options.InstallDirectory ('.download-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $staging -Force | Out-Null
        try {
            $download = Join-Path $staging $modScript
            Invoke-WebRequest -UseBasicParsing -Uri "$rawBase/mods/runelite/$modScript" -OutFile $download
            if ((Get-Item -LiteralPath $download).Length -eq 0) { throw "Downloaded $modScript is empty" }
            $target = Join-Path $modsDirectory $modScript
            Move-Item -LiteralPath $download -Destination $target -Force
            Unblock-File -LiteralPath $target
            Write-Note "Installed mods\$modScript"
        } finally {
            Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    # ----- main -----
    if ($Options.JagexLauncherPath -match '"') {
        throw '-JagexLauncherPath cannot contain a double quote (")'
    }

    if (-not (Test-Admin)) {
        if ($Options.Elevated) { throw 'Still not running as administrator after elevation' }
        Start-ElevatedCopy
        return
    }

    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
    $confPath = Resolve-SunshineConfig
    Write-Step "Sunshine config: $confPath"
    $appsPath = Resolve-SunshineApps $confPath
    $modsConfigPath = Join-Path $Options.InstallDirectory 'mods.json'
    $restart = $false

    if ($Options.Uninstall) {
        Write-Step "Removing the $runeLiteAppName app added by this installer from $appsPath"
        if (Update-SunshineApps $appsPath $null) { $restart = $true }
        Write-Step "Turning off the $runeLiteModName mod in mods.json"
        [void](Update-ModsConfig $modsConfigPath $false)
        $installed = Join-Path (Join-Path $Options.InstallDirectory 'mods') $modScript
        if (Test-Path -LiteralPath $installed) { Remove-Item -LiteralPath $installed -Force; Write-Note "Removed mods\$modScript" }
        if ($restart) { Restart-Sunshine }
        Write-Step 'Uninstalled the RuneLite mod. The display scripts are not affected.'
        return
    }

    if (-not (Test-Path -LiteralPath (Join-Path $Options.InstallDirectory 'SunshineVdd.psm1'))) {
        Write-Problem "The display scripts are not installed in $($Options.InstallDirectory) yet, and the mod does nothing without them. Run the main install command from the README too."
    }

    $launcher = $Options.JagexLauncherPath
    if ($launcher) {
        if (-not (Test-Path -LiteralPath $launcher)) { Write-Problem "JagexLauncher.exe not found at $launcher; using that path anyway" }
    } else {
        $launcher = Find-JagexLauncher
        if ($launcher) {
            Write-Note "Found the Jagex Launcher: $launcher"
        } else {
            $launcher = $defaultJagexLauncher
            Write-Problem "Could not find the Jagex Launcher; using the default path $launcher. Install it there, or re-run with -JagexLauncherPath <path>"
        }
    }

    Write-Step 'Installing the mod script'
    Install-ModScript
    Write-Step "Turning on the $runeLiteModName mod in mods.json"
    [void](Update-ModsConfig $modsConfigPath $true)
    Write-Step "Adding the $runeLiteAppName app to $appsPath"
    if (Update-SunshineApps $appsPath $launcher) { $restart = $true }
    if ($restart) { Restart-Sunshine }

    Write-Step "Done. Start the $runeLiteAppName app from Moonlight; Stretched Mode is on for the session and restored on Quit App."
    Write-Note 'RuneLite reads the setting at startup, so close an already-open RuneLite client first.'
}

# Only a real install.ps1 file can be relaunched by path; under `irm | iex` or a script block
# there is no file, so the elevated copy downloads the installer again.
$selfPath = $null
if ($MyInvocation.MyCommand.CommandType -eq 'ExternalScript' -and $MyInvocation.MyCommand.Path -and
    ((Split-Path -Leaf $MyInvocation.MyCommand.Path) -eq 'install.ps1')) {
    $selfPath = $MyInvocation.MyCommand.Path
}

$installerOptions = @{
    Uninstall          = [bool]$Uninstall
    JagexLauncherPath  = $JagexLauncherPath
    SunshineAppsPath   = $SunshineAppsPath
    SunshineConfigPath = $SunshineConfigPath
    ServiceName        = $ServiceName
    NoServiceRestart   = [bool]$NoServiceRestart
    InstallDirectory   = $InstallDirectory
    Ref                = $Ref
    Repository         = $Repository
    Elevated           = [bool]$Elevated
    ScriptPath         = $selfPath
}

try {
    Invoke-RuneLiteModInstaller -Options $installerOptions
} catch {
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
}
if ($Elevated) { [void](Read-Host 'Press Enter to close this window') }
