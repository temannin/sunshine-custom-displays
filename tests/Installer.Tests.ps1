# Tests install.ps1's questions, mods section and -StreamDisplay handling: runs the real installer as a script block, as the README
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
$stateDirectory = Join-Path $root 'SunshineVirtualDisplay\state'
$stateFile = Join-Path $stateDirectory 'state.json'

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
# $global:remote replaces files of the repository by their path; a $null one can't be downloaded.
$global:remote = @{}
$global:downloads = @()
function global:Invoke-WebRequest {
    param([switch]$UseBasicParsing, $TimeoutSec, $Uri, $OutFile)
    $global:downloads += $Uri
    $path = $Uri -replace '^https://raw\.githubusercontent\.com/[^/]+/[^/]+/[^/]+/', ''
    if ($global:remote.ContainsKey($path)) {
        if ($null -eq $global:remote[$path]) { throw "The remote name could not be resolved ($path)" }
        return [pscustomobject]@{ Content = $global:remote[$path] }
    }
    $file = Join-Path $repo $path
    if ($OutFile) { Copy-Item -LiteralPath $file -Destination $OutFile } else { [pscustomobject]@{ Content = [IO.File]::ReadAllText($file) } }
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
    Assert-Equal 4 $global:asked 'after asking what to stream, about the other monitors, to confirm and about mods'
    Assert-Equal $false (Test-Path -LiteralPath (Join-Path $install 'mods\runelite-stretched-mode.ps1')) 'and adds no mod'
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

    # --- Mods. This runs the real RuneLite installer, with only its administrator check replaced.
    $modInstaller = 'mods/runelite/install.ps1'
    $modText = [IO.File]::ReadAllText((Join-Path $repo $modInstaller))
    if (-not $modText.Contains($admin)) { throw "Could not find the administrator check in $modInstaller" }
    $modText = $modText.Replace('$p = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())', '').Replace($admin, 'return $true')
    $global:remote[$modInstaller] = $modText
    # The menu numbers below depend on the catalog, so list only RuneLite whatever else it has.
    $catalog = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText((Join-Path $repo 'mods/catalog.json')))
    $runeLiteOnly = ConvertTo-Json -Depth 5 -InputObject @{ mods = @($catalog.mods | Where-Object { $_.name -eq 'runelite-stretched-mode' }) }
    $global:remote['mods/catalog.json'] = $runeLiteOnly
    $modFile = Join-Path $install 'mods\runelite-stretched-mode.ps1'
    $modsJson = Join-Path $install 'mods.json'
    $appsJson = Join-Path $root 'apps.json'
    $ownMod = Join-Path $install 'mods\my-mod.ps1'
    function Get-Mods { return (ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($modsJson))) }
    function Get-AppNames { return (@((ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($appsJson))).apps | ForEach-Object { $_.name }) -join ',') }
    [IO.File]::WriteAllText($appsJson, '{"apps":[{"name":"Desktop"}]}')
    [IO.File]::WriteAllText($conf, "sunshine_name = Host`n")

    Assert-Equal "$list; look for the driver; restart Sunshine; restart Sunshine" (Ask '', '', '', '1', '1') 'a mod can be added right after the setup'
    Assert-Equal $true ($script:output -like '*1. RuneLite Stretched Mode `[not installed`]: ?*1. RuneLite Stretched Mode `[on`]: ?*') 'the list shows each mod with its state, and again after the change'
    Assert-Equal $true (Test-Path -LiteralPath $modFile) 'its script is installed'
    Assert-Equal $true (Get-Mods).'runelite-stretched-mode'.enabled 'it is on in mods.json'
    Assert-Equal 'Desktop,RuneLite' (Get-AppNames) 'and its app is in the apps.json beside the given sunshine.conf'

    [IO.File]::WriteAllText($modsJson, '{"runelite-stretched-mode":{"enabled":true,"apps":["RuneLite","Other"],"profile":"Main","runeliteDirectory":""},"my-mod":{"enabled":true,"apps":[],"x":1}}')
    [IO.File]::WriteAllText($ownMod, '# mine')
    $before = [IO.File]::ReadAllText($conf)
    Assert-Equal 'restart Sunshine' (Ask '3', '1', '1') 'a mod can be removed from an existing install without the display questions'
    Assert-Equal $before ([IO.File]::ReadAllText($conf)) 'which leaves sunshine.conf alone'
    Assert-Equal $false (Test-Path -LiteralPath $modFile) 'the script is gone'
    Assert-Equal 'Desktop' (Get-AppNames) 'and so is its app'
    Assert-Equal $false (Get-Mods).'runelite-stretched-mode'.enabled 'it is off in mods.json'
    Assert-Equal 'Main' (Get-Mods).'runelite-stretched-mode'.profile 'which keeps its settings'
    Assert-Equal $true ((Get-Mods).'my-mod'.enabled -and (Test-Path -LiteralPath $ownMod)) 'a mod the user added is kept'

    Assert-Equal '' (Ask '3', '1', '2') 'going back changes nothing'
    Assert-Equal $false (Test-Path -LiteralPath $modFile) 'and adds nothing'

    [IO.File]::WriteAllText($modFile, '# old')
    [void](Ask '3', '1', '1')
    Assert-Equal $true ($script:output -like '*`[off`]*1. Turn it on*2. Remove it*`[on`]*') 'a mod that is off can be turned on or removed'
    Assert-Equal $true (Get-Mods).'runelite-stretched-mode'.enabled 'turning it on works'

    $modState = Join-Path $stateDirectory 'mods\runelite-stretched-mode.json'
    New-Item -ItemType Directory -Path (Split-Path -Parent $modState) -Force | Out-Null
    [IO.File]::WriteAllText($modState, '{}')
    [void](Ask '3', '1')
    Assert-Equal $true ($script:output -like '*WARNING: A stream is still using this mod*') 'a mod in use is reported'
    Assert-Equal $true (Test-Path -LiteralPath $modFile) 'and Enter does not remove it'
    Remove-Item -LiteralPath $modState

    [IO.File]::WriteAllText($modFile, '# partly added')
    [IO.File]::WriteAllText($appsJson, '{"apps":[{"name":"Desktop"}]}')
    [void](Ask '3', '1', '2')
    Assert-Equal $true ($script:output -like '*`[on`]*1. Remove it*2. Reinstall it*') 'a mod that is on can be removed or reinstalled'
    Assert-Equal 'Desktop,RuneLite' (Get-AppNames) 'reinstalling adds what a partly failed add left out'
    Assert-Equal $false ([IO.File]::ReadAllText($modFile) -eq '# partly added') 'and updates its script'

    $module = Join-Path $install 'SunshineVdd.psm1'
    $moduleText = [IO.File]::ReadAllText($module)
    [IO.File]::WriteAllText($module, '# from before mods')
    Remove-Item -LiteralPath $modFile
    $global:downloads = @()
    [void](Ask '3', '1', '1')
    Assert-Equal $true ($script:output -like "*WARNING: The installed scripts cannot run mods. Choose 'Change settings or update' first*") 'scripts without mod support are reported'
    Assert-Equal $false (Test-Path -LiteralPath $modFile) 'and no mod is added'
    Assert-Equal 0 @($global:downloads | Where-Object { $_ -like '*/install.ps1' }).Count 'without running its installer'
    [IO.File]::WriteAllText($module, $moduleText)
    [void](Ask '3', '1', '1')

    $global:downloads = @()
    [void](Ask '3', '1', '1' @{ Repository = 'someone/fork'; Ref = 'v2' })
    [void](Ask '3', '1', '1' @{ Repository = 'someone/fork'; Ref = 'v2' })
    Assert-Equal 'mods/catalog.json,mods/runelite/install.ps1,mods/catalog.json,mods/runelite/install.ps1,mods/runelite/runelite-stretched-mode.ps1' `
        (($global:downloads | ForEach-Object { $_ -replace '^https://raw\.githubusercontent\.com/someone/fork/v2/', '' }) -join ',') `
        'the list, the installers and the mods all come from the repository and ref of the installer'

    $global:remote[$modInstaller] = 'param([switch]$Uninstall, $InstallDirectory, $SunshineConfigPath, $ServiceName, [switch]$NoServiceRestart, $Ref, $Repository) Write-Host "ERROR: no luck"'
    [void](Ask '3', '1', '1')
    Assert-Equal $true ($script:output -like '*ERROR: no luck*WARNING: RuneLite Stretched Mode should be not installed now, but is on*') 'an installer that failed is reported'
    $global:remote[$modInstaller] = '<html>Not a script'
    [void](Ask '3', '1', '1')
    Assert-Equal $true ($script:output -like '*WARNING: The installer of RuneLite Stretched Mode failed*Which mod*') 'and so is one that cannot run, before the list is shown again'

    $good = '{"name":"new-mod","folder":"new","title":"New mod","description":"Does things"}'
    $global:remote['mods/catalog.json'] = "{`"mods`":[$good,$good,null,7,{`"name`":`"x`"},$($good.Replace('"new"', '"../../other/repo/main/new"')),$($good.Replace('new-mod', '..\\evil'))]}"
    $global:remote['mods/new/install.ps1'] = 'param([switch]$Uninstall, $InstallDirectory, $SunshineConfigPath, $ServiceName, [switch]$NoServiceRestart, $Ref, $Repository) $global:calls += "new mod: $Uninstall"'
    Assert-Equal 'new mod: False' (Ask '3', '1', '1') 'a mod added to the catalog can be added without changing the installer'
    Assert-Equal 6 ([regex]::Matches($script:output, 'Skipped an invalid or repeated entry').Count) 'invalid entries are skipped'
    Assert-Equal $true ($script:output -like '*1. New mod*2. Add your own mod*3. None, finish*') 'and not listed'

    [IO.File]::WriteAllText($modsJson, '{ broken')
    Assert-Equal '' (Ask '3', '1', '1') 'a mods.json that cannot be read stops the mods section'
    Assert-Equal $true ($script:output -like '*WARNING: Mods cannot be added or removed now: *mods.json is not valid JSON*') 'and is reported'
    Assert-Equal '{ broken' ([IO.File]::ReadAllText($modsJson)) 'and left as it was'
    Remove-Item -LiteralPath $modsJson

    foreach ($bad in @($null, '', '<html>Sign in</html>', '[]', '{}', '{"mods":"x"}', '7')) {
        $global:remote['mods/catalog.json'] = $bad
        [IO.File]::WriteAllText($conf, "sunshine_name = Host`n")
        Assert-Equal "$list; look for the driver; restart Sunshine" (Ask) "the setup works with the catalog '$bad'"
        Assert-Equal $true ($script:output -like '*Done. Connect from*WARNING: The list of mods cannot be read, so none can be added now*' -and $script:output -notlike '*ERROR*') 'and says that mods are unavailable'
    }
    $global:remote['mods/catalog.json'] = '{"mods":[]}'
    [void](Ask '3')
    Assert-Equal $true ($script:output -like '*1. Add your own mod*2. None, finish*') 'an empty catalog is no problem'

    # --- The user's own mods. With only RuneLite in the catalog, 2 is "Add your own mod".
    $global:remote['mods/catalog.json'] = $runeLiteOnly
    $sources = Join-Path $root 'my scripts'
    New-Item -ItemType Directory -Path $sources -Force | Out-Null
    function New-Source([string]$Name, [string]$Text = '# x') {
        $path = Join-Path $sources $Name
        [IO.File]::WriteAllText($path, $Text)
        return $path
    }
    $ran = Join-Path $root 'ran.txt'
    $source = New-Source 'lights.ps1' "param(`$Phase, `$Settings, `$StatePath)`n[IO.File]::AppendAllText('$ran', `"`$Phase `$(`$Settings.color);`")"
    $copy = Join-Path $install 'mods\lights.ps1'
    $settings = '{"runelite-stretched-mode":{"enabled":false,"apps":["RuneLite"],"profile":"Main"},"by-hand":{"enabled":true},"lights":{"enabled":false,"apps":[],"color":"red"}}'
    [IO.File]::WriteAllText($modsJson, $settings)

    Assert-Equal '' (Ask '3', '2', $source) 'pressing Enter at the warning does not add the script'
    Assert-Equal $false (Test-Path -LiteralPath $copy) 'so it is not copied'
    Assert-Equal $settings ([IO.File]::ReadAllText($modsJson)) 'and mods.json stays as it was'
    Assert-Equal $true ($script:output -like '*WARNING: *lights.ps1 will run as administrator*takes no responsibility*at your own risk*2. No (default)*') 'the warning says what adding it means'

    Assert-Equal '' (Ask '3', '2', "`"$source`"", '1') 'a script on this PC can be added, without restarting Sunshine'
    Assert-Equal ([IO.File]::ReadAllText($source)) ([IO.File]::ReadAllText($copy)) 'it is copied into the mods folder'
    Assert-Equal $true ($script:output -like '*lights `[on, custom`]*') 'and listed as custom'
    Assert-Equal 'True red' "$((Get-Mods).lights.enabled) $((Get-Mods).lights.color)" 'it is on and keeps settings that were there'
    Assert-Equal 'False Main True' "$((Get-Mods).'runelite-stretched-mode'.enabled) $((Get-Mods).'runelite-stretched-mode'.profile) $((Get-Mods).'by-hand'.enabled)" 'other mods keep theirs'

    Import-Module (Join-Path $install 'SunshineVdd.psm1') -Force -DisableNameChecking
    Invoke-VddMods -Phase Connect -ScriptDirectory $install -StateDirectory $stateDirectory
    Assert-Equal 'Connect red;' "$(if (Test-Path -LiteralPath $ran) { [IO.File]::ReadAllText($ran) })" 'connect runs it with its settings'

    [void](Ask '3', '2', '2')
    Assert-Equal $true ($script:output -like '*lights `[on, custom`]*lights `[off, custom`]*') 'it can be turned off'
    [void](Ask '3', '2', '1')
    Assert-Equal $true ($script:output -like '*lights `[off, custom`]*lights `[on, custom`]*') 'and on again'

    $refused = @(
        @((New-Source 'runelite-stretched-mode.ps1'), 'is the name of a mod in the list', 'the name of a mod in the catalog'),
        @($source, 'already exists', 'the name of an installed mod'),
        @((New-Source 'my mod.ps1'), 'cannot be used as a mod name', 'a name with a space'),
        @((New-Source 'a.b.ps1'), 'cannot be used as a mod name', 'a name with a dot'),
        @((New-Source 'tool.txt'), 'is not a .ps1 file', 'another kind of file'),
        @((Join-Path $sources 'missing.ps1'), 'was not found', 'a missing file'),
        @('lights.ps1', 'full path', 'a relative path'),
        @('https://example.com/mod.ps1', 'full path', 'a web address'),
        @('\\server\share\mod.ps1', 'full path', 'a network path'),
        @('//server/share/mod.ps1', 'full path', 'a network path with slashes'))
    $before = [IO.File]::ReadAllText($modsJson)
    $files = @(Get-ChildItem -LiteralPath (Join-Path $install 'mods')).Count
    foreach ($case in $refused) {
        $global:downloads = @()
        [void](Ask '3', '3', $case[0])
        Assert-Equal $true ($script:output -like "*WARNING: *$($case[1])*" -and $script:output -notlike '*own risk*') "$($case[2]) is refused"
        Assert-Equal 'mods/catalog.json' (($global:downloads | ForEach-Object { $_ -replace '^.*/main/', '' }) -join ',') 'and nothing but the list is downloaded'
    }
    Assert-Equal $before ([IO.File]::ReadAllText($modsJson)) 'refused scripts leave mods.json alone'
    Assert-Equal $files @(Get-ChildItem -LiteralPath (Join-Path $install 'mods')).Count 'and the mods folder'

    $modState = Join-Path $stateDirectory 'mods\lights.json'
    New-Item -ItemType Directory -Path (Split-Path -Parent $modState) -Force | Out-Null
    [IO.File]::WriteAllText($modState, '{}')
    [void](Ask '3', '2')
    Assert-Equal $true ($script:output -like '*WARNING: A stream is still using this mod*') 'removing it while it has something to undo gives a warning'
    Assert-Equal $true ((Test-Path -LiteralPath $copy) -and (Test-Path -LiteralPath $modState)) 'and Enter keeps the mod and its state'
    Remove-Item -LiteralPath $modState

    $global:remote['mods/catalog.json'] = $null
    [void](Ask '3', '1', '2')
    Assert-Equal $true ($script:output -like '*1. lights `[on, custom`]*2. None, finish*lights `[off, custom`]*') 'without the catalog, the own mods can still be managed but not added'
    $global:remote['mods/catalog.json'] = "{`"mods`":[$($good.Replace('new-mod', 'lights'))]}"
    [void](Ask '3', '1', '2')
    Assert-Equal $true ($script:output -like '*1. lights `[off, custom`]*1. New mod `[not installed`]*' -and $script:output -notlike '*1. lights*2. New mod*') 'an own mod hides a catalog mod of the same name until it is removed'
    $global:remote['mods/catalog.json'] = $runeLiteOnly
    Assert-Equal $false (Test-Path -LiteralPath $copy) 'removing it deletes the copy'
    Assert-Equal $true (Test-Path -LiteralPath $source) 'but not the original'
    Assert-Equal 'False red' "$((Get-Mods).lights.enabled) $((Get-Mods).lights.color)" 'it is off in mods.json and keeps its settings'
    Assert-Equal $true (Get-Mods).'by-hand'.enabled 'and other mods stay on'

    [IO.File]::WriteAllText($modsJson, '{"lights":5}')
    [void](Ask '3', '2', $source, '1')
    Assert-Equal $true ($script:output -like '*WARNING: *lights entry*not a JSON object*') 'a mods.json entry that cannot be used is reported'
    Assert-Equal $false (Test-Path -LiteralPath $copy) 'and no copy stays behind'
    Remove-Item -LiteralPath $modsJson

    [IO.File]::WriteAllText($module, '# from before mods')
    [void](Ask '3', '2', $source, '1')
    Assert-Equal $true ($script:output -like '*WARNING: The installed scripts cannot run mods*' -and -not (Test-Path -LiteralPath $copy)) 'scripts without mod support get no own mod either'
    [IO.File]::WriteAllText($module, $moduleText)

    $global:remote = @{}
    $global:downloads = @()
    [void](Install)
    Assert-Equal 0 @($global:downloads | Where-Object { $_ -like '*/mods/*' }).Count 'an unattended install does not look for mods'

    $hostExe = (Get-Process -Id $PID).Path
    $result = $null | & $hostExe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $PSCommandPath -Unattended
    Assert-Equal 'asked 0; look for the driver; restart Sunshine' "$result" 'with nobody to answer, nothing is asked'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
if ($script:failed) { Write-Host "$($script:failed) failed"; exit 1 }
Write-Host 'All passed'
