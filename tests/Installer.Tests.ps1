# Tests install.ps1's questions and -StreamDisplay handling: runs the real installer as a script block, as the README
# does, with its downloads, service calls and child PowerShell processes replaced by stand-ins.
# Changes no Sunshine or display settings and needs no administrator rights:
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Installer.Tests.ps1
# -Unattended is used by the test itself, to run the installer where nobody can answer.
param([switch]$Unattended)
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
    if ($call -eq 'Set-StreamDisplay.ps1 -List -Json' -and -not $global:LASTEXITCODE) { ConvertTo-Json -InputObject @($global:monitors) -Compress }
}
$global:answers = @()
$global:asked = 0
function global:Read-Host {
    param($Prompt)
    $global:asked++
    if ($global:asked -gt $global:answers.Count) { return '' }
    return $global:answers[$global:asked - 1]
}
function New-Monitor([string]$Id, [string]$Name, [string]$Instance = '1') {
    [pscustomobject]@{ Target = "\\?\DISPLAY#$Id#$Instance"; MonitorId = $Id; Name = $Name; State = 'on' }
}
$acer = New-Monitor 'ACR06C1' 'XV272U'
$dummy = New-Monitor 'IDVED11' 'AOC28E850.HDR'
$dell = New-Monitor 'DELA0A3' 'DELL'
$global:monitors = @($acer, $dummy)

$text = [IO.File]::ReadAllText((Join-Path $repo 'install.ps1'))
$admin = 'return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)'
if (-not $text.Contains($admin)) { throw 'Could not find the administrator check in install.ps1' }
$unelevatedText = $text.Replace('$p = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())', '').Replace($admin, 'return $false')
$text = $text.Replace('$p = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())', '').Replace($admin, 'return $true')
$canAsk = 'if ($Options.NoPrompt -or -not [Environment]::UserInteractive'
if (-not $text.Contains($canAsk)) { throw 'Could not find the interactivity check in install.ps1' }
# $attended has someone to answer, $installer has nobody, and $asRun finds out for itself.
$asRun = [scriptblock]::Create($text)
$attended = [scriptblock]::Create($text.Replace($canAsk, "return `$true`n        $canAsk"))
$installer = [scriptblock]::Create($text.Replace($canAsk, "return `$false`n        $canAsk"))
$unelevated = [scriptblock]::Create($unelevatedText.Replace($canAsk, "return `$true`n        $canAsk"))
$unelevatedUnattended = [scriptblock]::Create($unelevatedText.Replace($canAsk, "return `$false`n        $canAsk"))

if ($Unattended) {
    $env:ProgramData = $root
    try {
        New-Item -ItemType Directory -Path $root -Force | Out-Null
        & $asRun -InstallDirectory $install -SunshineConfigPath $conf *> $null
        Write-Output "asked $global:asked; $($global:calls -join '; ')"
    } finally {
        Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
    }
    exit 0
}

# Runs the installer and returns what it did, joined by "; ". Its console output goes to $script:output.
function Install([hashtable]$Options = @{}) {
    $global:calls = @()
    $script:output = (& $installer -InstallDirectory $install -SunshineConfigPath $conf @Options *>&1 | ForEach-Object { "$_" }) -join "`n"
    return ($global:calls -join '; ')
}
# The same with someone at the console, who gives $Answers and then presses Enter.
function Ask([string[]]$Answers = @(), [hashtable]$Options = @{}) {
    $global:calls = @()
    $global:answers = $Answers
    $global:asked = 0
    $script:output = (& $attended -InstallDirectory $install -SunshineConfigPath $conf @Options *>&1 | ForEach-Object { "$_" }) -join "`n"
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

    Assert-Equal '' (Install @{ StreamDisplay = '\\.\DISPLAY2' }) 'a name that can change is refused'
    Assert-Equal $true ($script:output -like '*ERROR: *monitor ID*') 'and it says what to use'

    function global:Start-Process { param($FilePath, $Verb, $ArgumentList) $global:relaunched = $ArgumentList[-1] }
    & $unelevated -StreamDisplay "Dave's TV" *> $null
    Assert-Equal $true ([Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($global:relaunched)) -like "*-StreamDisplay 'Dave''s TV'*") 'the elevated copy gets the display'

    function Get-Relaunch { return [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($global:relaunched)) }
    Assert-Equal $true ((Get-Relaunch) -notmatch '-NoPrompt|-DisablePhysicalDisplays|-KeepOne') 'and no other choice'
    & $unelevatedUnattended *> $null
    Assert-Equal $true ((Get-Relaunch) -like '*-NoPrompt*') 'the elevated copy of an unattended run does not ask either'

    # --- The questions
    $list = 'Set-StreamDisplay.ps1 -List -Json'
    Remove-Item -LiteralPath $install -Recurse -Force -ErrorAction SilentlyContinue
    [IO.File]::WriteAllText($conf, "sunshine_name = Host`n")
    Assert-Equal $list (Ask '3', '', '2') 'declining only lists the monitors'
    Assert-Equal "sunshine_name = Host`n" ([IO.File]::ReadAllText($conf)) 'and leaves sunshine.conf alone'
    Assert-Equal $false (Test-Path -LiteralPath $install) 'and installs nothing'

    Assert-Equal "$list; look for the driver; restart Sunshine" (Ask) 'Enter all the way installs the virtual display'
    Assert-Equal 3 $global:asked 'after asking what to stream, about the other monitors and to confirm'
    Assert-Equal '' (Get-Extra (Get-Entry).do) 'with all monitors on'
    Assert-Equal $true ($script:output -like '*Virtual Display Driver was not found*') 'and warns that the driver is missing'

    Assert-Equal "$list; $find; restart Sunshine; $off" (Ask '', 'x', '9', '3') 'the dummy plug can be chosen, after invalid input'
    Assert-Equal $true ($script:output -like "*'x' is not one of the choices*'9' is not one of the choices*") 'which is asked again'
    Assert-Equal '-StreamDisplay "IDVED11"' (Get-Extra (Get-Entry).do) 'connect gets its monitor ID'

    $global:monitors = @($acer, $dell, $dummy)
    Assert-Equal "$list; $find; restart Sunshine; $off" (Ask '', '', '2', '3') 'one monitor can be kept on'
    Assert-Equal '-KeepOnePhysicalDisplay -PhysicalDisplayToKeep "DELA0A3" -StreamDisplay "IDVED11"' (Get-Extra (Get-Entry).do) 'the chosen one'
    $keepQuestion = ($script:output -split 'Which monitor stays on\?')[1] -split 'Summary'
    Assert-Equal $false ($keepQuestion[0] -like '*IDVED11*') 'the streamed monitor is not offered to keep'

    $text = [IO.File]::ReadAllText($conf).Replace('\"IDVED11\"","elevated"', '\"IDVED11\" -Scale 150","elevated"')
    [IO.File]::WriteAllText($conf, $text)
    Assert-Equal "$list; $find; $off" (Ask) 'Enter all the way on an existing install does not restart Sunshine'
    Assert-Equal $text ([IO.File]::ReadAllText($conf)) 'because the choices and hand-added parameters are the defaults'

    $global:monitors = @($acer)
    Assert-Equal "$list" (Ask) 'an installed stream display that is not connected can be kept'
    Assert-Equal $text ([IO.File]::ReadAllText($conf)) 'as it was'
    Assert-Equal $true ($script:output -like "*WARNING: 'IDVED11' is not connected*") 'with a warning'

    $global:failCall = '*-List*'
    Assert-Equal "$list" (Ask) 'an installed stream display can be kept when the monitors cannot be listed'
    Assert-Equal $true ($script:output -like "*Keep 'IDVED11', which could not be checked*WARNING: 'IDVED11' could not be checked*") 'it is reported as unchecked'
    Assert-Equal $false ($script:output -match 'is not connected( now|;)') 'not as unplugged'
    Assert-Equal $text ([IO.File]::ReadAllText($conf)) 'and stays as it was'
    Assert-Equal "$list; look for the driver" (Ask '', '1', '1', '2') 'monitors that cannot be listed do not stop the questions'
    Assert-Equal $true ($script:output -like '*cannot be listed*') 'which say so'
    $global:failCall = ''

    $twin = New-Monitor 'IDVED11' 'AOC28E850.HDR' '2'
    $global:monitors = @($dummy, $twin)
    [void](Ask '', '3')
    Assert-Equal $true ((Get-Extra (Get-Entry).do) -like '*-StreamDisplay "\\?\DISPLAY#IDVED11#2"*') 'a shared monitor ID is replaced by the device path'
    $global:monitors = @($acer, $dummy)

    Assert-Equal $true ((Ask '2') -like 'restart Sunshine*') 'an existing install can be uninstalled'
    Assert-Equal $null (Get-Entry) 'which removes the prep command'

    [void](Ask -Options @{ DisablePhysicalDisplays = $true })
    Assert-Equal 0 $global:asked 'a choice option skips the questions'

    Remove-Item -LiteralPath $install -Recurse -Force
    $before = [IO.File]::ReadAllText($conf)
    $global:calls = @()
    $global:asked = 0
    $global:relaunched = $null
    & $unelevated -ListDisplays -InstallDirectory $install -SunshineConfigPath $conf *> $null
    Assert-Equal 'Set-StreamDisplay.ps1 -List' ($global:calls -join '; ') 'listing the displays does nothing else'
    Assert-Equal 0 $global:asked 'asks nothing'
    Assert-Equal $null $global:relaunched 'needs no elevation'
    Assert-Equal $false (Test-Path -LiteralPath $install) 'installs nothing'
    Assert-Equal $before ([IO.File]::ReadAllText($conf)) 'and leaves sunshine.conf alone'

    $hostExe = (Get-Process -Id $PID).Path
    $result = $null | & $hostExe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $PSCommandPath -Unattended
    Assert-Equal 'asked 0; look for the driver; restart Sunshine' "$result" 'with nobody to answer, nothing is asked'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
if ($script:failed) { Write-Host "$($script:failed) failed"; exit 1 }
Write-Host 'All passed'
