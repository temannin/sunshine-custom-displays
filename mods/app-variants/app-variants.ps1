<#
.SYNOPSIS
    Mod: keep a second version of every Sunshine app that treats the monitors differently, such as
    "Desktop (monitors on)" next to "Desktop".

.DESCRIPTION
    Off by default; enable it in mods.json. Each version is a copy of its app with its own display
    commands in place of the global ones. When a session ends, the mod adds versions for new apps,
    copies changes from the originals, and removes the versions of apps that are gone.

    It only edits Sunshine's apps.json and mods.json, and backs them up first. Sunshine reads its apps
    when it starts, so changes show up in Moonlight after Sunshine or the PC restarts.

    Settings in mods.json:
      variants  The versions to keep. Each has a "suffix" for the name and "monitors": "on", "one" (keep
                the least demanding one on) or "off". Default: "(monitors on)" with the monitors on.
      exclude   Names of apps that get no other versions.
      sunshineConfigPath   Only for a sunshine.conf that isn't in the usual place.

    Only versions this mod made are changed or removed; mods\app-variants.json lists them.
#>
param(
    # Sync and Remove are for the mod's installer. They return $true if apps.json changed.
    [Parameter(Mandatory)][ValidateSet('Connect', 'Disconnect', 'Sync', 'Remove')][string]$Phase,
    $Settings,
    [string]$StatePath
)

$ErrorActionPreference = 'Stop'
$connectScript = 'Connect-VirtualDisplay.ps1'
$recordPath = Join-Path $PSScriptRoot 'app-variants.json'
$modsPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'mods.json'

# Strict mode is on, so a property that may be missing is looked up by name.
function Get-Value($Object, [string]$Name) {
    if ($Object -is [System.Management.Automation.PSCustomObject] -and $Object.PSObject.Properties[$Name]) {
        return $Object.PSObject.Properties[$Name].Value
    }
}

function Set-Value($Object, [string]$Name, $Value) {
    Add-Member -InputObject $Object -NotePropertyName $Name -NotePropertyValue $Value -Force
}

function Copy-Json($Value) {
    return (ConvertFrom-Json -InputObject (ConvertTo-Json -InputObject $Value -Depth 20))
}

function Read-Json([string]$Path) {
    try { $data = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($Path)) } catch {
        throw "Could not read $Path as JSON: $($_.Exception.Message)"
    }
    if ($data -isnot [System.Management.Automation.PSCustomObject]) { throw "$Path is not a JSON object" }
    return $data
}

function Save-Json([string]$Path, $Data, [switch]$Backup) {
    if ($Backup) {
        Copy-Item -LiteralPath $Path -Destination ('{0}.bak-{1}' -f $Path, (Get-Date -Format 'yyyyMMdd-HHmmss')) -Force
    }
    $json = (ConvertTo-Json -InputObject $Data -Depth 20) + [Environment]::NewLine
    [IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($false)))
}

# A value as text, with properties in the order of their names, because Sunshine sorts them when it saves.
function Get-Signature($Value) {
    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        $parts = @($Value.PSObject.Properties | Sort-Object Name | ForEach-Object { "$($_.Name)=" + (Get-Signature $_.Value) })
        return '{' + ($parts -join ';') + '}'
    }
    if ($Value -is [array]) { return '[' + (@($Value | ForEach-Object { Get-Signature $_ }) -join ',') + ']' }
    return (ConvertTo-Json -InputObject $Value -Compress)
}

function Resolve-SunshineConfig {
    $path = Get-Value $Settings 'sunshineConfigPath'
    if ($path) { return "$path" }
    $candidates = @()
    try {
        $image = (Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Services\SunshineService' -Name ImagePath).ImagePath
        # Like "C:\Program Files\Sunshine\tools\sunshinesvc.exe"
        $exe = ($image -replace '^\s*"([^"]+)".*$', '$1').Trim()
        $candidates += Join-Path (Split-Path -Parent (Split-Path -Parent $exe)) 'config\sunshine.conf'
    } catch { }
    $candidates += Join-Path $env:ProgramFiles 'Sunshine\config\sunshine.conf'
    foreach ($candidate in $candidates) { if (Test-Path -LiteralPath $candidate) { return $candidate } }
    throw "Could not find sunshine.conf (looked at: $($candidates -join ', ')); set sunshineConfigPath in mods.json"
}

function Get-Variants {
    $variants = Get-Value $Settings 'variants'
    if ($null -eq $variants) { $variants = @([pscustomobject]@{ suffix = '(monitors on)'; monitors = 'on' }) }
    foreach ($variant in @($variants)) {
        $suffix = "$(Get-Value $variant 'suffix')".Trim()
        $monitors = "$(Get-Value $variant 'monitors')"
        if (-not $suffix) { throw 'Every entry in variants needs a suffix' }
        if (@('on', 'one', 'off') -notcontains $monitors) { throw "monitors must be on, one or off, not '$monitors'" }
        [pscustomobject]@{ Suffix = $suffix; Monitors = $monitors }
    }
}

# What a connect command does with the monitors: on, one or off.
function Get-Monitors([string]$Command) {
    if ($Command -match '\s-DisablePhysicalDisplays\b') { return 'off' }
    if ($Command -match '\s-(KeepOnePhysicalDisplay|PhysicalDisplayToKeep)\b') { return 'one' }
    return 'on'
}

function Set-Monitors([string]$Command, [string]$Monitors) {
    $Command = $Command -replace '\s+-(DisablePhysicalDisplays|KeepOnePhysicalDisplay)\b', ''
    $Command = $Command -replace '\s+-PhysicalDisplayToKeep\s+("[^"]*"|\S+)', ''
    switch ($Monitors) {
        'off' { $Command += ' -DisablePhysicalDisplays' }
        'one' { $Command += ' -KeepOnePhysicalDisplay' }
    }
    return $Command
}

function Test-ConnectCommand($Command) { return "$(Get-Value $Command 'do')" -like "*$connectScript*" }

# Whether an app runs the display scripts itself instead of through the global commands.
function Test-OwnDisplay($App) {
    if ((Get-Value $App 'exclude-global-prep-cmd') -ne $true) { return $false }
    return @(@(Get-Value $App 'prep-cmd') | Where-Object { Test-ConnectCommand $_ }).Count -gt 0
}

# A mod limited to an app also runs for that app's new versions. Later changes to its list are kept.
function Update-ModApps([hashtable]$Wanted, [string[]]$Added, [string[]]$Removed) {
    if (-not (Test-Path -LiteralPath $modsPath) -or (-not $Added -and -not $Removed)) { return }
    $mods = Read-Json $modsPath
    $changed = $false
    foreach ($mod in $mods.PSObject.Properties) {
        $old = @(Get-Value $mod.Value 'apps' | Where-Object { $_ })
        if ($old.Count -eq 0) { continue }
        $new = @($old | Where-Object { $Removed -notcontains $_ })
        # An empty list would run the mod for every app.
        if ($new.Count -eq 0) { $new = $old }
        foreach ($name in $Added) {
            if ($new -contains $Wanted[$name] -and $new -notcontains $name) { $new += $name }
        }
        if (($new -join "`n") -cne ($old -join "`n")) { $mod.Value.apps = $new; $changed = $true }
    }
    if ($changed) { Save-Json $modsPath $mods -Backup }
}

# Brings the versions in line with their apps, or with -Remove deletes them. Returns $true if apps.json changed.
function Update-Apps([switch]$Remove) {
    $confPath = Resolve-SunshineConfig
    $appsPath = 'apps.json'
    $prepJson = $null
    foreach ($line in [IO.File]::ReadAllLines($confPath)) {
        if ($line -match '^\s*file_apps\s*=\s*(.+?)\s*$') { $appsPath = $Matches[1].Trim('"') }
        if ($line -match '^\s*global_prep_cmd\s*=\s*(.+)$') { $prepJson = $Matches[1] }
    }
    if (-not [IO.Path]::IsPathRooted($appsPath)) { $appsPath = Join-Path (Split-Path -Parent $confPath) $appsPath }

    $recorded = @()
    if (Test-Path -LiteralPath $recordPath) { $recorded = @(Get-Value (Read-Json $recordPath) 'names' | Where-Object { $_ }) }
    $root = Read-Json $appsPath
    $before = @(Get-Value $root 'apps' | Where-Object { $null -ne $_ })
    $names = @($before | ForEach-Object { "$(Get-Value $_ 'name')" })
    $exclude = @(Get-Value $Settings 'exclude' | Where-Object { $_ })

    $global = @()
    $variants = @()
    if (-not $Remove) {
        if ($prepJson) {
            # Assigned first: Windows PowerShell passes a JSON array on as a single object.
            $parsed = ConvertFrom-Json -InputObject $prepJson
            $global = @($parsed | Where-Object { $null -ne $_ })
        }
        $display = @($global | Where-Object { Test-ConnectCommand $_ })
        if ($display.Count -ne 1) { throw 'The display scripts are not in the global_prep_cmd of sunshine.conf; nothing was changed' }
        $current = Get-Monitors (Get-Value $display[0] 'do')
        foreach ($variant in @(Get-Variants)) {
            if ($variant.Monitors -ne $current) { $variants += $variant; continue }
            Write-Host "    No $($variant.Suffix) versions: that is what every app already does"
        }
    }

    # This mod's versions: the recorded ones, and any made by hand that look just the same.
    $made = @{}
    foreach ($app in $before) {
        $name = "$(Get-Value $app 'name')"
        if (-not (Test-OwnDisplay $app)) { continue }
        $ours = $recorded -contains $name
        foreach ($variant in $variants) {
            $end = " $($variant.Suffix)"
            if ($name.EndsWith($end) -and $names -contains $name.Substring(0, $name.Length - $end.Length)) { $ours = $true }
        }
        if ($ours) { $made[$name] = $true }
    }

    $wanted = @{}   # version name -> name of its app
    $after = @()
    foreach ($app in $before) {
        $name = "$(Get-Value $app 'name')"
        if ($made.ContainsKey($name)) { continue }
        $after += $app
        # An app that skips the global commands has a display setup of its own.
        if ($exclude -contains $name -or (Get-Value $app 'exclude-global-prep-cmd') -eq $true) { continue }
        foreach ($variant in $variants) {
            $newName = "$name $($variant.Suffix)"
            if ($wanted.ContainsKey($newName)) { continue }
            if ($names -contains $newName -and -not $made.ContainsKey($newName)) {
                Write-Host "    Left the app $newName alone; this mod did not make it"
                continue
            }
            $prep = @()
            foreach ($command in $global) {
                $command = Copy-Json $command
                if (Test-ConnectCommand $command) { $command.do = Set-Monitors $command.do $variant.Monitors }
                $prep += $command
            }
            $copy = Copy-Json $app
            $prep += @(Get-Value $copy 'prep-cmd' | Where-Object { $null -ne $_ })
            Set-Value $copy 'name' $newName
            Set-Value $copy 'exclude-global-prep-cmd' $true
            Set-Value $copy 'prep-cmd' $prep
            $after += $copy
            $wanted[$newName] = $name
        }
    }
    $added = @($wanted.Keys | Where-Object { -not $made.ContainsKey($_) } | Sort-Object)
    $removed = @($made.Keys | Where-Object { -not $wanted.ContainsKey($_) } | Sort-Object)

    # Compared without their order, because Sunshine also sorts the apps.
    $old = @($before | ForEach-Object { Get-Signature $_ } | Sort-Object) -join "`n"
    $new = @($after | ForEach-Object { Get-Signature $_ } | Sort-Object) -join "`n"
    $changed = $old -cne $new
    if ($changed) {
        Set-Value $root 'apps' $after
        Save-Json $appsPath $root -Backup
        foreach ($name in $added) { Write-Host "    Added $name" }
        foreach ($name in $removed) { Write-Host "    Removed $name" }
        if (-not $added -and -not $removed) { Write-Host '    Updated the versions from their apps' }
    }
    if ($Remove) {
        Remove-Item -LiteralPath $recordPath -Force -ErrorAction SilentlyContinue
    } else {
        Save-Json $recordPath ([pscustomobject]@{ names = @($wanted.Keys | Sort-Object) })
    }
    Update-ModApps $wanted $added $removed
    return $changed
}

switch ($Phase) {
    'Sync' { Update-Apps }
    'Remove' { Update-Apps -Remove }
    'Disconnect' {
        # Only output goes to the log, so the messages are passed on as output.
        $result = @(Update-Apps 6>&1)
        $result | Where-Object { $_ -isnot [bool] } | ForEach-Object { "$_".Trim() }
        if ($result -contains $true) { 'Restart Sunshine or the PC to see the change in Moonlight' }
    }
}
