# Tests install.ps1's -StreamDisplay handling: runs the real installer as a script block, as the README
# does, with its downloads, service calls and child PowerShell processes replaced by stand-ins.
# Changes no Sunshine or display settings and needs no administrator rights:
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Installer.Tests.ps1
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$root = Join-Path ([IO.Path]::GetTempPath()) ('vdd-install-' + [guid]::NewGuid().ToString('N'))
$install = Join-Path $root 'install'
$conf = Join-Path $root 'sunshine.conf'
$stateFile = Join-Path (Join-Path $install 'state') 'state.json'

$script:failed = 0
function Assert-Equal($Expected, $Actual, [string]$What) {
    if ($Expected -ceq $Actual) { Write-Host "ok   $What" } else {
        $script:failed++
        Write-Host "FAIL $What`n  expected: $Expected`n  actual:   $Actual" -ForegroundColor Red
    }
}

# Stand-ins. $global:calls records what the installer did, in order.
$global:calls = @()
$global:failCall = ''
function global:Invoke-WebRequest {
    param([switch]$UseBasicParsing, $Uri, $OutFile)
    Copy-Item -LiteralPath (Join-Path (Join-Path $repo 'scripts') ($Uri -split '/')[-1]) -Destination $OutFile
}
function global:Get-PnpDevice { [CmdletBinding()] param($Class) $global:calls += 'look for the driver' }
function global:Get-Service { [CmdletBinding()] param($Name) [pscustomobject]@{ Status = 'Running' } }
function global:Restart-Service { param($Name, [switch]$Force) $global:calls += 'restart Sunshine' }
function global:Unblock-File { param($LiteralPath) }
function global:powershell.exe {
    $i = [array]::IndexOf($args, '-File')
    $script = Split-Path -Leaf $args[$i + 1]
    $call = (@($script) + @($args | Select-Object -Skip ($i + 2))) -join ' '
    $global:calls += $call
    if ($script -eq 'Disconnect-VirtualDisplay.ps1') { Remove-Item -LiteralPath $stateFile }
    $global:LASTEXITCODE = [int]($global:failCall -and $call -like $global:failCall)
}

$text = [IO.File]::ReadAllText((Join-Path $repo 'install.ps1'))
$admin = 'return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)'
if (-not $text.Contains($admin)) { throw 'Could not find the administrator check in install.ps1' }
$unelevated = [scriptblock]::Create($text.Replace('$p = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())', '').Replace($admin, 'return $false'))
$text = $text.Replace('$p = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())', '').Replace($admin, 'return $true')
$installer = [scriptblock]::Create($text)

# Runs the installer and returns what it did, joined by "; ". Its console output goes to $script:output.
function Install([hashtable]$Options = @{}) {
    $global:calls = @()
    $script:output = (& $installer -InstallDirectory $install -SunshineConfigPath $conf @Options *>&1 | ForEach-Object { "$_" }) -join "`n"
    return ($global:calls -join '; ')
}
function Get-Entry {
    foreach ($line in [IO.File]::ReadAllLines($conf)) {
        if ($line -match '^global_prep_cmd = (.+)$') {
            $entries = ConvertFrom-Json -InputObject $Matches[1]
            return (@($entries) | Where-Object { "$($_.do)" -like '*Connect-VirtualDisplay.ps1*' })
        }
    }
}
function Get-Extra([string]$Command) { return ($Command -replace '^.*VirtualDisplay\.ps1"', '').Trim() }
function Add-Session {
    New-Item -ItemType Directory -Path (Split-Path -Parent $stateFile) -Force | Out-Null
    [IO.File]::WriteAllText($stateFile, '{}')
}

try {
    New-Item -ItemType Directory -Path $root -Force | Out-Null
    $env:ProgramData = $root
    [IO.File]::WriteAllText($conf, "sunshine_name = Host`nglobal_prep_cmd = [{`"do`":`"echo hi`",`"undo`":`"echo bye`"}]`n")
    $find = 'Set-StreamDisplay.ps1 -Find -Name IDVED11'
    $off = 'Set-StreamDisplay.ps1 -Off -Name IDVED11'
    $on = 'Set-StreamDisplay.ps1 -On -Name IDVED11'

    Assert-Equal 'look for the driver; restart Sunshine' (Install) 'without the option, no display is touched'
    Assert-Equal '' (Get-Extra (Get-Entry).do) 'without the option, connect gets no parameters'
    Assert-Equal '' (Get-Extra (Get-Entry).undo) 'without the option, undo gets no parameters'

    $before = [IO.File]::ReadAllText($conf)
    $global:failCall = '*-Find*'
    Assert-Equal $find (Install @{ StreamDisplay = 'IDVED11' }) 'a display that is not found stops the installer'
    Assert-Equal $before ([IO.File]::ReadAllText($conf)) 'before it changes sunshine.conf'
    Assert-Equal $true ($script:output -like '*ERROR: *exactly one connected monitor*') 'and it says why'
    $global:failCall = ''

    Assert-Equal "$find; restart Sunshine; $off" (Install @{ StreamDisplay = 'IDVED11' }) 'the option turns the display off, after Sunshine restarted, without looking for the driver'
    Assert-Equal '-StreamDisplay "IDVED11"' (Get-Extra (Get-Entry).do) 'connect gets the display'
    Assert-Equal '-StreamDisplay "IDVED11"' (Get-Extra (Get-Entry).undo) 'and so does undo'
    Assert-Equal $true ([IO.File]::ReadAllText($conf) -like '*echo hi*') 'other prep commands are kept'
    Assert-Equal "$find; $off" (Install @{ StreamDisplay = 'IDVED11' }) 'updating checks that it is off'

    Assert-Equal "$find; restart Sunshine; $off" (Install @{ StreamDisplay = 'IDVED11'; PhysicalDisplayToKeep = 'ACR06C1' }) 'it combines with a monitor to keep'
    Assert-Equal '-KeepOnePhysicalDisplay -PhysicalDisplayToKeep "ACR06C1" -StreamDisplay "IDVED11"' (Get-Extra (Get-Entry).do) 'and connect gets both'
    Assert-Equal '-StreamDisplay "IDVED11"' (Get-Extra (Get-Entry).undo) 'but undo only the display'

    Add-Session
    Assert-Equal "$find" (Install @{ StreamDisplay = 'IDVED11'; PhysicalDisplayToKeep = 'ACR06C1' }) 'updating during a stream leaves the displays alone'
    Assert-Equal $true ($script:output -like '*Quit App*') 'and says what to do'
    Assert-Equal "$find; restart Sunshine; Disconnect-VirtualDisplay.ps1; $off" (Install @{ StreamDisplay = 'IDVED11'; DisablePhysicalDisplays = $true }) 'a session that outlives the restart is restored first'

    Assert-Equal "Set-StreamDisplay.ps1 -Find -Name AOC28E850.HDR; restart Sunshine; $on; Set-StreamDisplay.ps1 -Off -Name AOC28E850.HDR" (Install @{ StreamDisplay = 'AOC28E850.HDR' }) `
        'another value turns the former display on before turning the new one off'
    [void](Install @{ StreamDisplay = 'IDVED11' })
    Assert-Equal "look for the driver; restart Sunshine; $on" (Install) 'rerunning without the option turns the display on again'
    Assert-Equal '' (Get-Extra (Get-Entry).do) 'and connect uses the virtual display again'

    [void](Install @{ StreamDisplay = 'IDVED11' })
    Add-Session
    Assert-Equal 'look for the driver' (Install @{ NoServiceRestart = $true }) 'dropping the option during a stream without a restart leaves the displays alone'
    Assert-Equal $true ($script:output -like "*turn 'IDVED11' on in Settings*") 'and says how to get the display back'
    Remove-Item -LiteralPath $stateFile

    [void](Install @{ StreamDisplay = 'IDVED11' })
    $global:failCall = '*-Off*'
    [void](Install @{ StreamDisplay = 'IDVED11' })
    Assert-Equal $true ($script:output -like "*WARNING: Could not turn 'IDVED11' off*") 'a display that cannot be turned off is reported'
    $global:failCall = ''

    Add-Session
    Assert-Equal "Disconnect-VirtualDisplay.ps1; restart Sunshine; $on" (Install @{ Uninstall = $true }) 'uninstalling restores the session and turns the display on'
    Assert-Equal $false (Test-Path -LiteralPath (Join-Path $install 'Set-StreamDisplay.ps1')) 'and removes the script after using it'
    Assert-Equal $null (Get-Entry) 'and the prep command'

    Assert-Equal 'Set-StreamDisplay.ps1 -List' (Install @{ ListDisplays = $true }) 'listing the displays does nothing else'
    Assert-Equal '' (Install @{ StreamDisplay = '\\.\DISPLAY2' }) 'a name that can change is refused'
    Assert-Equal $true ($script:output -like '*ERROR: *monitor ID*') 'and it says what to use'

    function global:Start-Process { param($FilePath, $Verb, $ArgumentList) $global:relaunched = $ArgumentList[-1] }
    & $unelevated -StreamDisplay "Dave's TV" *> $null
    Assert-Equal $true ([Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($global:relaunched)) -like "*-StreamDisplay 'Dave''s TV'*") 'the elevated copy gets the display'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
if ($script:failed) { Write-Host "$($script:failed) failed"; exit 1 }
Write-Host 'All passed'
