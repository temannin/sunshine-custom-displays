# mods/smooth-scroll/install.ps1 - set up the Smooth Scrolling mod: one command, nothing else to do.
#
#   Install:    irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/mods/smooth-scroll/install.ps1 | iex
#   Uninstall:  & ([scriptblock]::Create((irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/mods/smooth-scroll/install.ps1))) -Uninstall
#
# What it does:
#   1. Relaunches itself elevated if needed (one UAC prompt).
#   2. Downloads the mod script into %ProgramData%\SunshineVirtualDisplay\mods.
#   3. Turns the smooth-scroll mod on in mods.json (only its "enabled" flag; the rest of your
#      settings are kept).
# -Uninstall stops the mod's helper if a stream still runs it, turns the mod off and deletes the
# mod script. Sunshine's own configuration is not touched, so it is never restarted.
#
# This only sets up the mod. The display scripts come from the main install.ps1 in the repository root.
# The file is meant to run through Invoke-Expression, so it never calls `exit` (that would close
# the caller's shell) and does not rely on $PSScriptRoot.

param(
    [switch]$Uninstall,
    # The main installer passes these three to every mod; this one has no use for them.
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

function Invoke-SmoothScrollModInstaller {
    param($Options)

    $ErrorActionPreference = 'Stop'
    $modName = 'smooth-scroll'
    $modScript = "$modName.ps1"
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
        $argText += '-InstallDirectory ' + (ConvertTo-PsLiteral $Options.InstallDirectory)
        $argText += '-Ref ' + (ConvertTo-PsLiteral $Options.Ref)
        $argText += '-Repository ' + (ConvertTo-PsLiteral $Options.Repository)

        if ($Options.ScriptPath) {
            $invoke = '& ' + (ConvertTo-PsLiteral $Options.ScriptPath)
        } else {
            # Piped through iex: there is no file to relaunch, so download this installer again.
            $invoke = '[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072; ' +
            '& ([scriptblock]::Create((Invoke-RestMethod -UseBasicParsing ' + (ConvertTo-PsLiteral "$rawBase/mods/smooth-scroll/install.ps1") + ')))'
        }
        $command = $invoke + ' ' + ($argText -join ' ')
        $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
        $exe = (Get-Process -Id $PID).Path
        Write-Step 'Administrator rights are needed; approve the Windows prompt to continue in a new window'
        Start-Process -FilePath $exe -Verb RunAs -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $encoded)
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

    # Sets "enabled" for the mod in mods.json and nothing else, except that a missing entry is added
    # with the default settings. Returns $true when the file was changed.
    function Update-ModsConfig([string]$Path, [bool]$Enable) {
        $root = Read-JsonObject $Path 'mods.json'
        if (-not $root) {
            if (-not $Enable) { return $false }
            $root = [pscustomobject]@{}
        }
        $property = $root.PSObject.Properties[$modName]
        $entry = $null
        if ($property -and $null -ne $property.Value) {
            if ($property.Value -isnot [System.Management.Automation.PSCustomObject]) {
                throw "The $modName entry in $Path is not a JSON object; fix it by hand first"
            }
            $entry = $property.Value
        }
        if (-not $entry) {
            if (-not $Enable) { return $false }
            $entry = [pscustomobject][ordered]@{ enabled = $false; apps = @('Desktop'); speed = 1; glide = 1.6; touchpadApps = @('msedge', 'chrome'); clients = @('iPad') }
            Add-Member -InputObject $root -NotePropertyName $modName -NotePropertyValue $entry -Force
        }
        if (($entry.enabled -eq $true) -eq $Enable) {
            Write-Note "$modName is already $(if ($Enable) { 'on' } else { 'off' }) in mods.json"
            return $false
        }
        Add-Member -InputObject $entry -NotePropertyName 'enabled' -NotePropertyValue $Enable -Force
        Save-JsonFile $Path $root 'mods.json'
        return $true
    }

    # Downloads the mod script into the install directory's mods folder (replacing an older copy).
    function Install-ModScript {
        $modsDirectory = Join-Path $Options.InstallDirectory 'mods'
        New-Item -ItemType Directory -Path $modsDirectory -Force | Out-Null
        $staging = Join-Path $Options.InstallDirectory ('.download-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $staging -Force | Out-Null
        try {
            $download = Join-Path $staging $modScript
            Invoke-WebRequest -UseBasicParsing -Uri "$rawBase/mods/smooth-scroll/$modScript" -OutFile $download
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
    if (-not (Test-Admin)) {
        if ($Options.Elevated) { throw 'Still not running as administrator after elevation' }
        Start-ElevatedCopy
        return
    }

    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
    $modsConfigPath = Join-Path $Options.InstallDirectory 'mods.json'

    if ($Options.Uninstall) {
        $installed = Join-Path (Join-Path $Options.InstallDirectory 'mods') $modScript
        $statePath = Join-Path $env:ProgramData "SunshineVirtualDisplay\state\mods\$modName.json"
        if ((Test-Path -LiteralPath $installed) -and (Test-Path -LiteralPath $statePath)) {
            Write-Step 'Stopping smooth scrolling'
            try { & $installed -Phase Disconnect -StatePath $statePath | ForEach-Object { Write-Note $_ } } catch {
                Write-Problem "Could not stop it: $($_.Exception.Message). Signing out of Windows does"
            }
        }
        Write-Step "Turning off the $modName mod in mods.json"
        [void](Update-ModsConfig $modsConfigPath $false)
        if (Test-Path -LiteralPath $installed) { Remove-Item -LiteralPath $installed -Force; Write-Note "Removed mods\$modScript" }
        Write-Step 'Uninstalled the Smooth Scrolling mod. The display scripts are not affected.'
        return
    }

    if (-not (Test-Path -LiteralPath (Join-Path $Options.InstallDirectory 'SunshineVdd.psm1'))) {
        Write-Problem "The display scripts are not installed in $($Options.InstallDirectory) yet, and the mod does nothing without them. Run the main install command from the README too."
    }

    Write-Step 'Installing the mod script'
    Install-ModScript
    Write-Step "Turning on the $modName mod in mods.json"
    [void](Update-ModsConfig $modsConfigPath $true)
    $entry = (Read-JsonObject $modsConfigPath 'mods.json').$modName
    $clients = @($entry.clients | Where-Object { $_ })
    $for = if ($clients.Count -gt 0) { "clients named $($clients -join ', ')" } else { 'every client' }
    $apps = @($entry.apps | Where-Object { $_ })
    $in = if ($apps.Count -gt 0) { "the Sunshine apps $($apps -join ', ')" } else { 'every Sunshine app' }
    Write-Step "Done. The mod runs for $for in $in, from the next session you start in Moonlight."
    Write-Note "Change ""speed"", ""glide"", ""apps"" and ""clients"" in $modsConfigPath"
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
    InstallDirectory   = $InstallDirectory
    Ref                = $Ref
    Repository         = $Repository
    Elevated           = [bool]$Elevated
    ScriptPath         = $selfPath
}

try {
    Invoke-SmoothScrollModInstaller -Options $installerOptions
} catch {
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
}
if ($Elevated) { [void](Read-Host 'Press Enter to close this window') }
