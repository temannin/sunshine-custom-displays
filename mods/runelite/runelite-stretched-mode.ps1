<#
.SYNOPSIS
    Mod: turn RuneLite's Stretched Mode plugin on for the stream, and put it back afterwards.

.DESCRIPTION
    Off by default; enable it in mods.json. Edits one key in the RuneLite profile's settings file.
    RuneLite reads that file only at startup, so a client that is already running keeps its
    current setting until it is restarted.

    Settings in mods.json:
      profile            RuneLite profile name. Empty = the active profile. Set it if your character
                         has its own default profile in RuneLite.
      runeliteDirectory  Empty = %USERPROFILE%\.runelite.
#>
param(
    [Parameter(Mandatory)][ValidateSet('Connect', 'Disconnect')][string]$Phase,
    $Settings,
    [Parameter(Mandatory)][string]$StatePath
)

$ErrorActionPreference = 'Stop'
$key = 'runelite.stretchedmodeplugin'
$utf8 = New-Object System.Text.UTF8Encoding($false)

function Get-ProfileFile {
    param([string]$RuneLiteDirectory, [string]$ProfileName)
    $directory = Join-Path $RuneLiteDirectory 'profiles2'
    $index = Join-Path $directory 'profiles.json'
    if (-not (Test-Path -LiteralPath $index)) { throw "RuneLite profile list not found: $index (user $env:USERNAME)" }
    $data = [IO.File]::ReadAllText($index) | ConvertFrom-Json
    # Names starting with $ are RuneLite's internal profiles.
    $profiles = @($data.profiles | Where-Object { $_ -and -not ([string]$_.name).StartsWith('$') })
    if ($ProfileName) {
        $match = @($profiles | Where-Object { $_.name -eq $ProfileName })
        if ($match.Count -eq 0) { throw "RuneLite has no profile named '$ProfileName'" }
    } else {
        $match = @($profiles | Where-Object { $_.active -eq $true })
        if ($match.Count -eq 0) { $match = $profiles }
        if ($match.Count -eq 0) { throw 'RuneLite has no profiles yet; start it once first' }
        # Started from the Jagex Launcher, RuneLite prefers a profile set as the character's default
        # over the active one. The character isn't known yet, so only point it out.
        $defaults = @($profiles | Where-Object { $_.id -ne $match[0].id -and $_.PSObject.Properties['defaultForRsProfiles'] -and @($_.defaultForRsProfiles | Where-Object { $_ }).Count -gt 0 })
        if ($defaults.Count -gt 0) {
            Write-VddLog "RuneLite may open a character's default profile instead of '$($match[0].name)': $(@($defaults | ForEach-Object { $_.name }) -join ', '). Set ""profile"" in mods.json to choose one" 'WARN'
        }
    }
    $file = Join-Path $directory ('{0}-{1}.properties' -f $match[0].name, $match[0].id)
    if (-not (Test-Path -LiteralPath $file)) { throw "RuneLite profile file not found: $file" }
    return $file
}

# Sets the key to $Value ($null removes it) and leaves every other line alone. Returns the previous
# value, or $null if the key was missing. Takes the same .lck file lock RuneLite takes when it
# saves, because RuneLite is often shutting down while the undo command runs.
function Set-ProfileValue {
    param([string]$Path, $Value)
    $lockPath = "$Path.lck"
    $share = [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete
    $lock = New-Object System.IO.FileStream($lockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, $share)
    try {
        $deadline = (Get-Date).AddSeconds(5)
        while ($true) {
            try { $lock.Lock(0, [long]::MaxValue); break } catch {
                if ((Get-Date) -ge $deadline) { throw "RuneLite kept $lockPath locked for 5 seconds" }
                Start-Sleep -Milliseconds 100
            }
        }

        $text = [IO.File]::ReadAllText($Path, $utf8)
        $newline = "`n"
        if ($text.Contains("`r`n")) { $newline = "`r`n" }
        $previous = $null
        $lines = New-Object System.Collections.Generic.List[string]
        foreach ($line in ($text.TrimEnd([char[]]"`r`n") -split "`r?`n")) {
            if ($line -match ('^\s*' + [regex]::Escape($key) + '\s*[=:]\s*(.*?)\s*$')) {
                $previous = $Matches[1]
            } else {
                $lines.Add($line)
            }
        }
        if ($previous -ne $Value) {
            if ($null -ne $Value) { $lines.Add("$key=$Value") }
            $temp = "$Path.sunshine-tmp"
            [IO.File]::WriteAllText($temp, (($lines -join $newline) + $newline), $utf8)
            Move-Item -LiteralPath $temp -Destination $Path -Force
        }
        return $previous
    } finally {
        $lock.Dispose()
        Remove-Item -LiteralPath $lockPath -Force -ErrorAction SilentlyContinue
    }
}

if ($Phase -eq 'Connect') {
    $directory = [string]$Settings.runeliteDirectory
    if (-not $directory) { $directory = Join-Path $env:USERPROFILE '.runelite' }
    $file = Get-ProfileFile -RuneLiteDirectory $directory -ProfileName ([string]$Settings.profile)

    # State left by a session whose undo never ran holds the real original value: undo it first.
    if (Test-Path -LiteralPath $StatePath) {
        $old = [IO.File]::ReadAllText($StatePath) | ConvertFrom-Json
        if (Test-Path -LiteralPath $old.File) { [void](Set-ProfileValue -Path $old.File -Value $old.Previous) }
        Remove-Item -LiteralPath $StatePath -Force
    }

    $previous = Set-ProfileValue -Path $file -Value 'true'
    $record = [pscustomobject]@{ File = $file; Previous = $previous }
    [IO.File]::WriteAllText($StatePath, ($record | ConvertTo-Json), $utf8)
    Write-Output "Stretched Mode on in $file (was: $(if ($null -eq $previous) { 'not set' } else { $previous }))"
    if (@(Get-Process -Name 'RuneLite' -ErrorAction SilentlyContinue).Count -gt 0) {
        Write-Output 'RuneLite is already running; restart it to pick up the change'
    }
} else {
    if (-not (Test-Path -LiteralPath $StatePath)) { return }
    $old = [IO.File]::ReadAllText($StatePath) | ConvertFrom-Json
    if (Test-Path -LiteralPath $old.File) {
        [void](Set-ProfileValue -Path $old.File -Value $old.Previous)
        Write-Output "Stretched Mode put back in $($old.File) ($(if ($null -eq $old.Previous) { 'not set' } else { $old.Previous }))"
    } else {
        Write-Output "Profile file no longer exists: $($old.File)"
    }
    Remove-Item -LiteralPath $StatePath -Force
}
