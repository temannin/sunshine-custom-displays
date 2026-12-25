# mods/app-variants/install.ps1 - set up the App Versions mod.
#
#   Install, in PowerShell as administrator:
#     irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/mods/app-variants/install.ps1 | iex
#   Or pick it in the main installer, under Add or remove mods. That can also remove it.
#
# What it does:
#   1. Downloads the mod script into the install directory's mods folder.
#   2. Turns the app-variants mod on in mods.json (the rest of your settings are kept).
#   3. Adds the other versions of your apps to Sunshine's apps.json, which is backed up first.
#   4. Restarts the Sunshine service if apps.json changed.
# -Uninstall removes the versions the mod made, turns the mod off, deletes the mod script, and restarts
# Sunshine if apps.json changed. Your own apps are kept.
#
# The file runs through Invoke-Expression or as a script block, so it never calls `exit`.

param(
    [switch]$Uninstall,
    # Default: found through the Sunshine service, else %ProgramFiles%\Sunshine\config\sunshine.conf.
    [string]$SunshineConfigPath,
    [string]$ServiceName = 'SunshineService',
    [switch]$NoServiceRestart,
    # Where the main installer put the scripts.
    [string]$InstallDirectory = (Join-Path $env:ProgramData 'SunshineVirtualDisplay'),
    # Branch, tag, or commit to download the mod from.
    [string]$Ref = 'main',
    [string]$Repository = 'temannin/sunshine-custom-displays'
)

function Invoke-AppVariantsModInstaller {
    param($Options)

    $ErrorActionPreference = 'Stop'
    $modName = 'app-variants'
    $modsDirectory = Join-Path $Options.InstallDirectory 'mods'
    $installed = Join-Path $modsDirectory "$modName.ps1"
    $configPath = Join-Path $Options.InstallDirectory 'mods.json'

    function Write-Step([string]$Message) { Write-Host "==> $Message" -ForegroundColor Cyan }
    function Write-Note([string]$Message) { Write-Host "    $Message" }
    function Write-Problem([string]$Message) { Write-Host "    WARNING: $Message" -ForegroundColor Yellow }

    function Test-Admin {
        $p = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
        return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    }

    function Read-ModsConfig {
        if (-not (Test-Path -LiteralPath $configPath)) { return [pscustomobject]@{} }
        try { $data = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($configPath)) } catch {
            throw "Could not parse $configPath as JSON; fix it by hand first: $($_.Exception.Message)"
        }
        if ($data -isnot [System.Management.Automation.PSCustomObject]) { throw "$configPath is not a JSON object; fix it by hand first" }
        return $data
    }

    # Turns the mod on or off and returns its settings. A missing entry is added with the defaults.
    function Set-ModEnabled([bool]$Enable) {
        $root = Read-ModsConfig
        $before = ConvertTo-Json -InputObject $root -Depth 20
        $entry = $null
        if ($root.PSObject.Properties[$modName]) { $entry = $root.$modName }
        if ($entry -isnot [System.Management.Automation.PSCustomObject]) {
            if (-not $Enable) { return [pscustomobject]@{} }
            $variant = [pscustomobject][ordered]@{ suffix = '(monitors on)'; monitors = 'on' }
            $entry = [pscustomobject][ordered]@{ enabled = $false; apps = @(); variants = @($variant); exclude = @() }
            Add-Member -InputObject $root -NotePropertyName $modName -NotePropertyValue $entry -Force
        }
        Add-Member -InputObject $entry -NotePropertyName 'enabled' -NotePropertyValue $Enable -Force
        if ($Options.SunshineConfigPath) {
            Add-Member -InputObject $entry -NotePropertyName 'sunshineConfigPath' -NotePropertyValue $Options.SunshineConfigPath -Force
        }
        $after = ConvertTo-Json -InputObject $root -Depth 20
        if ($after -cne $before) {
            if (Test-Path -LiteralPath $configPath) {
                Copy-Item -LiteralPath $configPath -Destination ('{0}.bak-{1}' -f $configPath, (Get-Date -Format 'yyyyMMdd-HHmmss')) -Force
            }
            [IO.File]::WriteAllText($configPath, $after + [Environment]::NewLine, (New-Object System.Text.UTF8Encoding($false)))
            Write-Note "Updated $configPath"
        }
        return $entry
    }

    function Restart-Sunshine {
        if ($Options.NoServiceRestart) { Write-Problem 'Restart Sunshine yourself to see the change (-NoServiceRestart)'; return }
        if (-not (Get-Service -Name $Options.ServiceName -ErrorAction SilentlyContinue)) {
            Write-Problem "Service $($Options.ServiceName) not found; restart Sunshine yourself to see the change"
            return
        }
        Write-Step "Restarting $($Options.ServiceName) (active streams will disconnect)"
        Restart-Service -Name $Options.ServiceName -Force
    }

    # ----- main -----
    if (-not (Test-Admin)) {
        throw 'Administrator rights are needed. Open PowerShell with Run as administrator and try again, or use the main installer'
    }

    if ($Options.Uninstall) {
        $changed = $false
        Write-Step "Turning off the $modName mod in mods.json"
        $settings = Set-ModEnabled $false
        if (Test-Path -LiteralPath $installed) {
            Write-Step 'Removing the app versions this mod made'
            $changed = & $installed -Phase Remove -Settings $settings
            Remove-Item -LiteralPath $installed -Force
        }
        if ($changed) { Restart-Sunshine }
        Write-Step 'Uninstalled the App Versions mod. Your own apps and the display scripts are not affected.'
        return
    }

    Write-Step 'Installing the mod script'
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
    New-Item -ItemType Directory -Path $modsDirectory -Force | Out-Null
    $download = "$installed.download"
    try {
        $uri = "https://raw.githubusercontent.com/$($Options.Repository)/$($Options.Ref)/mods/$modName/$modName.ps1"
        Invoke-WebRequest -UseBasicParsing -Uri $uri -OutFile $download
        if ((Get-Item -LiteralPath $download).Length -eq 0) { throw "Downloaded $modName.ps1 is empty" }
        Move-Item -LiteralPath $download -Destination $installed -Force
    } finally {
        Remove-Item -LiteralPath $download -Force -ErrorAction SilentlyContinue
    }

    Write-Step "Turning on the $modName mod in mods.json"
    $settings = Set-ModEnabled $true

    Write-Step 'Adding the app versions to Sunshine'
    try {
        if (& $installed -Phase Sync -Settings $settings) { Restart-Sunshine } else { Write-Note 'Nothing to change' }
    } catch {
        # The mod tries again after each session, so this doesn't undo the installation.
        Write-Problem $_.Exception.Message
    }
    Write-Step 'Done. The versions follow your Sunshine apps each time a session ends.'
    Write-Note "Change ""variants"" and ""exclude"" in $configPath"
}

$installerOptions = @{
    Uninstall          = [bool]$Uninstall
    SunshineConfigPath = $SunshineConfigPath
    ServiceName        = $ServiceName
    NoServiceRestart   = [bool]$NoServiceRestart
    InstallDirectory   = $InstallDirectory
    Ref                = $Ref
    Repository         = $Repository
}

try {
    Invoke-AppVariantsModInstaller -Options $installerOptions
} catch {
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
}
