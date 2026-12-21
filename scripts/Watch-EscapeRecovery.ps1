<#
.SYNOPSIS
    Triple-Esc recovery: restores the physical displays when Esc is pressed three times quickly on a
    keyboard connected to the PC.

.DESCRIPTION
    Connect-VirtualDisplay.ps1 -DisablePhysicalDisplays starts this script in the background after a
    successful setup, so that the person at the PC can get the monitors back if the stream fails or
    the undo command never runs. Don't run it by hand; it is started (and stopped) for you.

    It reads keyboard input through Raw Input, which reports the device each key press came from, and
    counts only presses from keyboards that are connected to this PC:
      - Esc keys the streaming client sends through SendInput (Sunshine's fallback input path) carry
        no device and are ignored;
      - Esc keys from Sunshine's virtual keyboard (libvirtualhid) come from a software device; when
        three of them arrive, the device is identified as software and ignored from then on.
    Three presses of Esc on one keyboard within -WindowSeconds, with no other key pressed on that
    keyboard in between (held-down repeats don't count), run Disconnect-VirtualDisplay.ps1, which
    turns the virtual display off and restores the layout saved when the stream started. Esc still
    reaches the app in the foreground as usual.

    The listener exits by itself when the saved state goes away (the session ended or the displays
    were restored), when its record in the state directory is removed or names another listener,
    and after -MaxHours. If the restore fails, it keeps the state and listens again for a retry.
    Every step goes to the shared log file.

    Limitations: Windows doesn't deliver keyboard input to it while the lock screen, the sign-in
    screen or a UAC prompt has the keyboard, and software that forwards another computer's keyboard
    with SendInput (Synergy, Barrier, Input Leap, Mouse without Borders) doesn't count.
#>
[CmdletBinding()]
param(
    # Default: %ProgramData%\SunshineVirtualDisplay\state.
    [string]$StateDirectory,
    # Default: %ProgramData%\SunshineVirtualDisplay\logs\sunshine-vdd.log.
    [string]$LogPath,
    # The CreatedAt value of the state file this listener belongs to.
    [string]$Session,
    # Three Esc presses within this many seconds trigger the restore (0.3 to 10).
    [double]$WindowSeconds = 1.5,
    # The listener exits after this many hours even if the session never ends (0 = no limit).
    [double]$MaxHours = 24,
    # Passed to Disconnect-VirtualDisplay.ps1.
    [string[]]$DeviceHardwareId = @('Root\MttVDD'),
    [string[]]$DeviceFriendlyName = @('Virtual Display Driver', 'IddSampleDriver Device HDR'),
    [string[]]$AdapterName = @('Virtual Display Driver', 'IddSampleDriver Device HDR'),
    [string]$MonitorIdPattern = 'MTT1337'
)

$ErrorActionPreference = 'Stop'

$dataDir = $env:ProgramData
if (-not $dataDir) { $dataDir = [Environment]::GetFolderPath('CommonApplicationData') }
if (-not $LogPath) { $LogPath = Join-Path $dataDir 'SunshineVirtualDisplay\logs\sunshine-vdd.log' }
try {
    $scriptDir = $PSScriptRoot
    if (-not $scriptDir -and $MyInvocation.MyCommand.Path) { $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path }
    if (-not $scriptDir) { throw 'Could not determine the folder this script is in' }
    if (-not $StateDirectory) { $StateDirectory = Join-Path $dataDir 'SunshineVirtualDisplay\state' }
    Import-Module (Join-Path $scriptDir 'SunshineVdd.psm1') -Force -DisableNameChecking
    Initialize-VddLog -Path $LogPath
} catch {
    $line = '{0} [ERROR] [pid {1}] Watch-EscapeRecovery could not start: {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'), $PID, $_
    try {
        $logDir = Split-Path -Parent $LogPath
        if ($logDir -and -not (Test-Path -LiteralPath $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
        Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8
    } catch { }
    exit 1
}

if (-not ('SunshineVdd.EscWatch' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Threading;

namespace SunshineVdd
{
    public class EscTrigger
    {
        public IntPtr Device;
        public string DeviceName;
    }

    // Counts Esc presses per keyboard through Raw Input (RIDEV_INPUTSINK, so input arrives whichever
    // window has the focus) on a hidden window owned by a background thread. Input injected with
    // SendInput has no device (hDevice == 0) and is never counted. Esc is not swallowed.
    public static class EscWatch
    {
        delegate IntPtr WndProcDelegate(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct WNDCLASSEX
        {
            public uint cbSize;
            public uint style;
            public IntPtr lpfnWndProc;
            public int cbClsExtra;
            public int cbWndExtra;
            public IntPtr hInstance;
            public IntPtr hIcon;
            public IntPtr hCursor;
            public IntPtr hbrBackground;
            public string lpszMenuName;
            public string lpszClassName;
            public IntPtr hIconSm;
        }

        [StructLayout(LayoutKind.Sequential)]
        struct MSG
        {
            public IntPtr hwnd;
            public uint message;
            public IntPtr wParam;
            public IntPtr lParam;
            public uint time;
            public int ptX;
            public int ptY;
        }

        [StructLayout(LayoutKind.Sequential)]
        struct RAWINPUTDEVICE
        {
            public ushort usUsagePage;
            public ushort usUsage;
            public uint dwFlags;
            public IntPtr hwndTarget;
        }

        [StructLayout(LayoutKind.Sequential)]
        struct RAWINPUTDEVICELIST
        {
            public IntPtr hDevice;
            public uint dwType;
        }

        [DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Unicode, EntryPoint = "RegisterClassExW")]
        static extern ushort RegisterClassEx(ref WNDCLASSEX lpwcx);

        [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "UnregisterClassW")]
        static extern bool UnregisterClass(string lpClassName, IntPtr hInstance);

        [DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Unicode, EntryPoint = "CreateWindowExW")]
        static extern IntPtr CreateWindowEx(uint dwExStyle, string lpClassName, string lpWindowName, uint dwStyle,
            int x, int y, int nWidth, int nHeight, IntPtr hWndParent, IntPtr hMenu, IntPtr hInstance, IntPtr lpParam);

        [DllImport("user32.dll")]
        static extern bool DestroyWindow(IntPtr hWnd);

        [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "DefWindowProcW")]
        static extern IntPtr DefWindowProc(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);

        [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "GetMessageW")]
        static extern int GetMessage(out MSG lpMsg, IntPtr hWnd, uint wMsgFilterMin, uint wMsgFilterMax);

        [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "PeekMessageW")]
        static extern bool PeekMessage(out MSG lpMsg, IntPtr hWnd, uint wMsgFilterMin, uint wMsgFilterMax, uint wRemoveMsg);

        [DllImport("user32.dll")]
        static extern bool TranslateMessage(ref MSG lpMsg);

        [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "DispatchMessageW")]
        static extern IntPtr DispatchMessage(ref MSG lpMsg);

        [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "PostThreadMessageW")]
        static extern bool PostThreadMessage(uint idThread, uint msg, IntPtr wParam, IntPtr lParam);

        [DllImport("user32.dll", SetLastError = true)]
        static extern bool RegisterRawInputDevices([In] RAWINPUTDEVICE[] pRawInputDevices, uint uiNumDevices, uint cbSize);

        [DllImport("user32.dll")]
        static extern uint GetRawInputData(IntPtr hRawInput, uint uiCommand, IntPtr pData, ref uint pcbSize, uint cbSizeHeader);

        [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "GetRawInputDeviceInfoW")]
        static extern uint GetRawInputDeviceInfo(IntPtr hDevice, uint uiCommand, IntPtr pData, ref uint pcbSize);

        [DllImport("user32.dll", SetLastError = true)]
        static extern uint GetRawInputDeviceList(IntPtr pRawInputDeviceList, ref uint puiNumDevices, uint cbSize);

        [DllImport("kernel32.dll")]
        static extern uint GetCurrentThreadId();

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, EntryPoint = "GetModuleHandleW")]
        static extern IntPtr GetModuleHandle(string lpModuleName);

        const uint WM_QUIT = 0x0012;
        const uint WM_INPUT = 0x00FF;
        const uint WS_POPUP = 0x80000000;
        const uint WS_EX_TOOLWINDOW = 0x00000080;
        const uint WS_EX_NOACTIVATE = 0x08000000;
        const uint RIDEV_INPUTSINK = 0x00000100;
        const uint RID_INPUT = 0x10000003;
        const uint RIDI_DEVICENAME = 0x20000007;
        const uint RIM_TYPEKEYBOARD = 1;
        const ushort RI_KEY_BREAK = 0x01;
        const ushort RI_KEY_E0 = 0x02;
        const ushort VK_ESCAPE = 0x1B;
        const ushort SCANCODE_ESCAPE = 0x01;
        const int Required = 3;

        static readonly object Sync = new object();
        static readonly Dictionary<IntPtr, List<uint>> Presses = new Dictionary<IntPtr, List<uint>>();
        static readonly Dictionary<IntPtr, bool> EscDown = new Dictionary<IntPtr, bool>();
        static readonly Dictionary<IntPtr, bool> Ignored = new Dictionary<IntPtr, bool>(); // a set (HashSet needs System.Core)
        static WndProcDelegate wndProc;
        static Thread worker;
        static uint workerThreadId;
        static ManualResetEvent started;
        static string startError;
        static uint windowMs = 1500;
        static EscTrigger trigger;

        // Set when one keyboard produced three Esc presses within the window. TakeTrigger resets it.
        public static readonly ManualResetEvent Triggered = new ManualResetEvent(false);

        // Esc presses seen: from keyboards that count, injected (no device), and from ignored devices.
        public static int CountedPresses;
        public static int InjectedPresses;
        public static int IgnoredPresses;

        // Error that ended the input thread after it started, if any.
        public static string LastError;

        public static bool IsRunning
        {
            get { Thread t = worker; return t != null && t.IsAlive; }
        }

        // Starts listening. Returns null on success, or a description of what failed.
        public static string Start(int windowMilliseconds)
        {
            Stop();
            lock (Sync)
            {
                windowMs = (uint)Math.Max(100, windowMilliseconds);
                Presses.Clear();
                EscDown.Clear();
                trigger = null;
                Triggered.Reset();
            }
            startError = null;
            LastError = null;
            started = new ManualResetEvent(false);
            worker = new Thread(Run);
            worker.IsBackground = true;
            worker.Name = "SunshineVdd Esc listener";
            worker.Start();
            if (!started.WaitOne(10000)) return "the input thread did not start within 10 seconds";
            return startError;
        }

        public static void Stop()
        {
            Thread t = worker;
            if (t == null) return;
            if (t.IsAlive)
            {
                PostThreadMessage(workerThreadId, WM_QUIT, IntPtr.Zero, IntPtr.Zero);
                t.Join(5000);
            }
            worker = null;
        }

        // Returns the keyboard that produced the triple press and re-arms, or null if none did.
        public static EscTrigger TakeTrigger()
        {
            lock (Sync)
            {
                EscTrigger t = trigger;
                trigger = null;
                Triggered.Reset();
                return t;
            }
        }

        // Stops counting presses from a device (for example Sunshine's virtual keyboard).
        public static void Ignore(IntPtr device)
        {
            lock (Sync)
            {
                Ignored[device] = true;
                Presses.Remove(device);
            }
        }

        // Device names (\\?\HID#...) of every keyboard Raw Input knows about.
        public static List<string> ListKeyboards()
        {
            List<string> result = new List<string>();
            uint size = (uint)Marshal.SizeOf(typeof(RAWINPUTDEVICELIST));
            uint count = 0;
            if (GetRawInputDeviceList(IntPtr.Zero, ref count, size) != 0 || count == 0) return result;
            count += 4; // room for devices that arrive between the two calls
            IntPtr buffer = Marshal.AllocHGlobal((int)(count * size));
            try
            {
                uint got = GetRawInputDeviceList(buffer, ref count, size);
                if (got == uint.MaxValue) return result;
                for (uint i = 0; i < got; i++)
                {
                    RAWINPUTDEVICELIST d = (RAWINPUTDEVICELIST)Marshal.PtrToStructure(new IntPtr(buffer.ToInt64() + i * size), typeof(RAWINPUTDEVICELIST));
                    if (d.dwType == RIM_TYPEKEYBOARD) result.Add(GetDeviceName(d.hDevice));
                }
            }
            finally
            {
                Marshal.FreeHGlobal(buffer);
            }
            return result;
        }

        // Returns "" when the name can't be read; never throws (it runs on the input path).
        static string GetDeviceName(IntPtr device)
        {
            try
            {
                uint chars = 0;
                GetRawInputDeviceInfo(device, RIDI_DEVICENAME, IntPtr.Zero, ref chars);
                if (chars == 0 || chars > 4096) return "";
                IntPtr buffer = Marshal.AllocHGlobal((int)(chars + 1) * 2);
                try
                {
                    if (GetRawInputDeviceInfo(device, RIDI_DEVICENAME, buffer, ref chars) == uint.MaxValue) return "";
                    string name = Marshal.PtrToStringUni(buffer);
                    return name ?? "";
                }
                finally
                {
                    Marshal.FreeHGlobal(buffer);
                }
            }
            catch (Exception)
            {
                return "";
            }
        }

        static void Run()
        {
            IntPtr hInstance = GetModuleHandle(null);
            string className = "SunshineVddEscWatch" + Environment.TickCount.ToString();
            bool registered = false;
            IntPtr hwnd = IntPtr.Zero;
            try
            {
                MSG msg;
                PeekMessage(out msg, IntPtr.Zero, 0, 0, 0); // creates this thread's message queue
                workerThreadId = GetCurrentThreadId();
                wndProc = WndProc;
                WNDCLASSEX wc = new WNDCLASSEX();
                wc.cbSize = (uint)Marshal.SizeOf(typeof(WNDCLASSEX));
                wc.lpfnWndProc = Marshal.GetFunctionPointerForDelegate(wndProc);
                wc.hInstance = hInstance;
                wc.lpszClassName = className;
                if (RegisterClassEx(ref wc) == 0)
                {
                    startError = "RegisterClassEx failed with Win32 error " + Marshal.GetLastWin32Error();
                    return;
                }
                registered = true;
                // A hidden (never shown) window: Raw Input with RIDEV_INPUTSINK needs a target window.
                hwnd = CreateWindowEx(WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE, className, "Sunshine virtual display Esc listener", WS_POPUP,
                    0, 0, 0, 0, IntPtr.Zero, IntPtr.Zero, hInstance, IntPtr.Zero);
                if (hwnd == IntPtr.Zero)
                {
                    startError = "CreateWindowEx failed with Win32 error " + Marshal.GetLastWin32Error();
                    return;
                }
                RAWINPUTDEVICE[] devices = new RAWINPUTDEVICE[1];
                devices[0].usUsagePage = 0x01; // generic desktop
                devices[0].usUsage = 0x06;     // keyboard
                devices[0].dwFlags = RIDEV_INPUTSINK;
                devices[0].hwndTarget = hwnd;
                if (!RegisterRawInputDevices(devices, 1, (uint)Marshal.SizeOf(typeof(RAWINPUTDEVICE))))
                {
                    startError = "RegisterRawInputDevices failed with Win32 error " + Marshal.GetLastWin32Error();
                    return;
                }
                started.Set();
                while (GetMessage(out msg, IntPtr.Zero, 0, 0) > 0)
                {
                    TranslateMessage(ref msg);
                    DispatchMessage(ref msg);
                }
            }
            catch (Exception e)
            {
                if (startError == null) startError = e.Message;
                LastError = e.Message;
            }
            finally
            {
                if (hwnd != IntPtr.Zero) DestroyWindow(hwnd);
                if (registered) UnregisterClass(className, hInstance);
                started.Set();
            }
        }

        static IntPtr WndProc(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam)
        {
            if (msg == WM_INPUT)
            {
                try { OnInput(lParam); }
                catch (Exception e) { LastError = e.Message; }
            }
            return DefWindowProc(hWnd, msg, wParam, lParam);
        }

        static void OnInput(IntPtr hRawInput)
        {
            uint headerSize = (uint)(8 + 2 * IntPtr.Size); // RAWINPUTHEADER
            uint size = 0;
            GetRawInputData(hRawInput, RID_INPUT, IntPtr.Zero, ref size, headerSize);
            if (size < headerSize + 16 || size > 4096) return;
            IntPtr buffer = Marshal.AllocHGlobal((int)size);
            try
            {
                if (GetRawInputData(hRawInput, RID_INPUT, buffer, ref size, headerSize) == uint.MaxValue) return;
                if ((uint)Marshal.ReadInt32(buffer, 0) != RIM_TYPEKEYBOARD) return;
                IntPtr device = Marshal.ReadIntPtr(buffer, 8);
                int k = (int)headerSize; // RAWKEYBOARD: MakeCode, Flags, Reserved, VKey (USHORT each), Message, ExtraInformation
                ushort makeCode = (ushort)Marshal.ReadInt16(buffer, k);
                ushort flags = (ushort)Marshal.ReadInt16(buffer, k + 2);
                ushort vkey = (ushort)Marshal.ReadInt16(buffer, k + 6);
                bool isEsc = vkey == VK_ESCAPE || (makeCode == SCANCODE_ESCAPE && (flags & RI_KEY_E0) == 0);
                OnKey(device, isEsc, (flags & RI_KEY_BREAK) != 0, unchecked((uint)Environment.TickCount));
            }
            finally
            {
                Marshal.FreeHGlobal(buffer);
            }
        }

        static void OnKey(IntPtr device, bool isEsc, bool isRelease, uint now)
        {
            lock (Sync)
            {
                if (device == IntPtr.Zero)
                {
                    if (isEsc && !isRelease) InjectedPresses++;
                    return;
                }
                if (Ignored.ContainsKey(device))
                {
                    if (isEsc && !isRelease) IgnoredPresses++;
                    return;
                }
                List<uint> times;
                if (!isEsc)
                {
                    // Another key on the same keyboard breaks the sequence.
                    if (!isRelease && Presses.TryGetValue(device, out times)) times.Clear();
                    return;
                }
                if (isRelease)
                {
                    EscDown[device] = false;
                    return;
                }
                bool down;
                if (EscDown.TryGetValue(device, out down) && down) return; // held down: auto-repeat
                EscDown[device] = true;
                CountedPresses++;
                if (!Presses.TryGetValue(device, out times))
                {
                    times = new List<uint>();
                    Presses[device] = times;
                }
                uint window = windowMs;
                times.RemoveAll(delegate(uint t) { return unchecked(now - t) > window; });
                times.Add(now);
                if (times.Count >= Required && trigger == null)
                {
                    times.Clear();
                    EscTrigger fired = new EscTrigger();
                    fired.Device = device;
                    fired.DeviceName = GetDeviceName(device);
                    trigger = fired;
                    Triggered.Set();
                }
            }
        }
    }
}
'@
}

function Write-ListenerLog {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Message, [string]$Level = 'INFO')
    Write-VddLog "Esc listener: $Message" $Level
}

# PnP instance ID (HID\VID_046D&PID_C31C\7&2A...) from a Raw Input device name
# (\\?\HID#VID_046D&PID_C31C#7&2A...#{884b96c3-56ef-11d1-bc8c-00a0c91405dd}).
function Get-InstanceIdFromDeviceName {
    param([string]$DeviceName)
    $m = [regex]::Match([string]$DeviceName, '^\\\\[?.]\\(.+)#\{[0-9A-Fa-f-]+\}$')
    if (-not $m.Success) { return '' }
    return ($m.Groups[1].Value -replace '#', '\')
}

# Works out whether a keyboard is connected to this PC. Every keyboard sits at the end of a chain
# of parent devices. A software keyboard (Sunshine's libvirtualhid keyboard below ROOT\LIBVIRTUALHID,
# or any other virtual HID driver) descends from a root-enumerated (ROOT\...) or software (SWD\...)
# device. A physical one descends from a bus (USB, Bluetooth, PS/2 or I2C through ACPI), which only
# leads back to the ACPI root ROOT\ACPI_HAL\0000. A keyboard that can't be identified counts as
# physical: locking out the person at the PC is worse than a false trigger.
$script:KeyboardInfo = @{}
function Get-KeyboardInfo {
    param([string]$DeviceName)
    if ($script:KeyboardInfo.ContainsKey($DeviceName)) { return $script:KeyboardInfo[$DeviceName] }
    $id = Get-InstanceIdFromDeviceName $DeviceName
    $name = ''
    $chain = @()
    $why = ''
    if (-not $id) {
        $why = 'device name not recognised'
    } else {
        try { $name = [string](Get-PnpDevice -InstanceId $id -ErrorAction Stop).FriendlyName } catch { }
        $current = $id
        for ($i = 0; $i -lt 16 -and $current; $i++) {
            $chain += $current
            $parent = $null
            try { $parent = [string](Get-PnpDeviceProperty -InstanceId $current -KeyName 'DEVPKEY_Device_Parent' -ErrorAction Stop).Data } catch {
                if ($i -eq 0) { $why = "parent device unknown ($($_.Exception.Message))" }
                break
            }
            if (-not $parent -or $parent -like 'HTREE\ROOT*') { break }
            $current = $parent
        }
    }
    $software = @($chain | Where-Object { ($_ -match '^(ROOT|SWD)\\') -and ($_ -notmatch '^ROOT\\ACPI_HAL\\') })
    $physical = $software.Count -eq 0
    if ($physical -and -not $why -and $chain.Count -lt 2) { $why = 'no parent device found' }
    $label = $name
    if (-not $label) { $label = 'keyboard' }
    $text = "$label [$id]"
    if (-not $id) { $text = "keyboard $DeviceName" }
    if ($software.Count -gt 0) {
        $text += " (software device below $($software[0]))"
    } elseif ($why) {
        $text += " (could not identify it: $why; counts as a local keyboard)"
    } else {
        $text += ' (local keyboard)'
    }
    $info = [pscustomobject]@{ Physical = $physical; Text = $text }
    $script:KeyboardInfo[$DeviceName] = $info
    return $info
}

# Runs Disconnect-VirtualDisplay.ps1 in a separate PowerShell process (it ends with `exit`) and
# returns its exit code. It logs to the same file.
function Invoke-Restore {
    $disconnect = Join-Path $scriptDir 'Disconnect-VirtualDisplay.ps1'
    if (-not (Test-Path -LiteralPath $disconnect)) { throw "Disconnect-VirtualDisplay.ps1 not found next to this script ($disconnect)" }
    $command = New-VddEncodedCommand -ScriptPath $disconnect -Parameters @{
        StateDirectory     = $StateDirectory
        LogPath            = $LogPath
        DeviceHardwareId   = $DeviceHardwareId
        DeviceFriendlyName = $DeviceFriendlyName
        AdapterName        = $AdapterName
        MonitorIdPattern   = $MonitorIdPattern
    }
    $p = Start-VddHiddenPowerShell -EncodedCommand $command
    Write-ListenerLog "running Disconnect-VirtualDisplay.ps1 (pid $($p.Id))"
    $p.WaitForExit()
    return $p.ExitCode
}

$self = [Diagnostics.Process]::GetCurrentProcess()
$myCommand = $null
$missingState = 0
$missingRecord = 0

# Returns why the listener should exit, or $null to keep listening. Read errors (a file being
# replaced at that moment) and a file missing only once in a row are not reasons to exit.
function Get-ExitReason {
    $sessionNow = $null
    try { $sessionNow = Get-VddStateSessionId -StateDirectory $StateDirectory } catch { return $null }
    if ($null -eq $sessionNow) {
        $script:missingState++
        if ($script:missingState -ge 2) { return 'the saved state is gone (the session ended or the displays were restored)' }
    } else {
        $script:missingState = 0
        if ($sessionNow -ne $Session) { return "the saved state now belongs to another session ($sessionNow)" }
    }
    $record = $null
    try { $record = Read-VddEscapeListenerRecord -StateDirectory $StateDirectory } catch { return $null }
    if ($null -eq $record) {
        $script:missingRecord++
        if ($script:missingRecord -ge 2) { return 'its record was removed (it was stopped)' }
    } else {
        $script:missingRecord = 0
        if ([string]$record.Pid -ne [string]$PID) { return "another listener (pid $($record.Pid)) replaced it" }
        $script:myCommand = [string]$record.Command
    }
    if ($MaxHours -gt 0 -and ((Get-Date) - $self.StartTime).TotalHours -ge $MaxHours) { return "it has run for the maximum of $MaxHours hours" }
    return $null
}

function Remove-OwnRecord {
    try {
        $record = Read-VddEscapeListenerRecord -StateDirectory $StateDirectory
        if ($record -and [string]$record.Pid -eq [string]$PID) { Remove-Item -LiteralPath (Get-VddEscapeListenerPath $StateDirectory) -Force }
    } catch { Write-ListenerLog "could not remove its record: $($_.Exception.Message)" 'WARN' }
}

$mutex = $null
$ownsMutex = $false
$exitCode = 0
try {
    $desk = '?'
    try { $desk = [SunshineVdd.Desk]::Describe() } catch { }
    Write-ListenerLog ("start (session {0}, {1}, PS {2})" -f $self.SessionId, $desk, $PSVersionTable.PSVersion)
    if (-not $Session) { throw 'no -Session given; this script is started by Connect-VirtualDisplay.ps1' }
    if ($WindowSeconds -lt 0.3 -or $WindowSeconds -gt 10) {
        Write-ListenerLog "-WindowSeconds $WindowSeconds is outside 0.3-10; using 1.5" 'WARN'
        $WindowSeconds = 1.5
    }

    # One listener per Windows session, even if two were started at the same time.
    $mutex = New-Object System.Threading.Mutex($false, 'Local\SunshineVirtualDisplayEscListener')
    try { $ownsMutex = $mutex.WaitOne(15000) } catch [System.Threading.AbandonedMutexException] { $ownsMutex = $true }
    if (-not $ownsMutex) { throw 'another triple-Esc listener is still running in this session' }
    $reason = Get-ExitReason
    if ($reason) { Write-ListenerLog "exiting before it started listening: $reason"; return }

    foreach ($kb in @([SunshineVdd.EscWatch]::ListKeyboards())) { Write-ListenerLog ('keyboard: ' + (Get-KeyboardInfo $kb).Text) }

    $err = [SunshineVdd.EscWatch]::Start([int]($WindowSeconds * 1000))
    if ($err) { throw "could not listen for keyboard input: $err" }
    Write-ListenerLog "listening: press Esc 3 times within $WindowSeconds s on a keyboard connected to this PC to restore the physical displays"

    while ($true) {
        if ([SunshineVdd.EscWatch]::Triggered.WaitOne(1000)) {
            $trigger = [SunshineVdd.EscWatch]::TakeTrigger()
            if (-not $trigger) { continue }
            $kb = Get-KeyboardInfo $trigger.DeviceName
            if (-not $kb.Physical) {
                Write-ListenerLog "ignoring Esc pressed 3 times on $($kb.Text), and any more Esc presses from it: it is not a keyboard connected to this PC (Sunshine's virtual input)"
                [SunshineVdd.EscWatch]::Ignore($trigger.Device)
                continue
            }
            Write-ListenerLog "Esc pressed 3 times within $WindowSeconds s on $($kb.Text): restoring the physical displays" 'WARN'
            [SunshineVdd.EscWatch]::Stop()
            # Drop the record first, so Disconnect-VirtualDisplay.ps1 doesn't stop this process.
            Remove-OwnRecord
            $code = -1
            try { $code = Invoke-Restore } catch { Write-ListenerLog "restore could not run: $($_.Exception.Message)" 'ERROR' }
            if ($code -eq 0) {
                Write-ListenerLog 'Disconnect-VirtualDisplay.ps1 restored the displays; exiting'
                break
            }
            $sessionNow = $null
            try { $sessionNow = Get-VddStateSessionId -StateDirectory $StateDirectory } catch { }
            if ($null -eq $sessionNow -or $sessionNow -ne $Session) {
                Write-ListenerLog "Disconnect-VirtualDisplay.ps1 exited with code $code and the saved state is gone; exiting" 'WARN'
                break
            }
            # The restore failed and kept the state: listen again so the person at the PC can retry.
            if ($myCommand) {
                Write-VddEscapeListenerRecord -StateDirectory $StateDirectory -ProcessId $PID -StartTime $self.StartTime -EncodedCommand $myCommand
            } else {
                Write-ListenerLog 'no record of the command that started it; Disconnect-VirtualDisplay.ps1 will not be able to start it again' 'WARN'
                Write-VddEscapeListenerRecord -StateDirectory $StateDirectory -ProcessId $PID -StartTime $self.StartTime -EncodedCommand ''
            }
            $missingRecord = 0
            $err = [SunshineVdd.EscWatch]::Start([int]($WindowSeconds * 1000))
            if ($err) { throw "could not listen for keyboard input again: $err" }
            Write-ListenerLog "Disconnect-VirtualDisplay.ps1 exited with code $code (state kept); listening again: press Esc 3 times to retry" 'WARN'
            continue
        }
        $reason = Get-ExitReason
        if ($reason) {
            Write-ListenerLog "exiting: $reason"
            break
        }
        if (-not [SunshineVdd.EscWatch]::IsRunning) {
            Write-ListenerLog "the input thread stopped ($([SunshineVdd.EscWatch]::LastError)); starting it again" 'WARN'
            $err = [SunshineVdd.EscWatch]::Start([int]($WindowSeconds * 1000))
            if ($err) { throw "could not listen for keyboard input again: $err" }
        }
    }
} catch {
    Write-ListenerLog "failed: $($_.Exception.Message)" 'ERROR'
    if ($_.ScriptStackTrace) { Write-VddLog "Stack: $($_.ScriptStackTrace)" 'DEBUG' }
    $exitCode = 1
} finally {
    try { [SunshineVdd.EscWatch]::Stop() } catch { }
    Remove-OwnRecord
    try {
        Write-ListenerLog ('stopped; Esc presses counted: {0}, ignored as injected input: {1}, ignored from software keyboards: {2}' -f
            [SunshineVdd.EscWatch]::CountedPresses, [SunshineVdd.EscWatch]::InjectedPresses, [SunshineVdd.EscWatch]::IgnoredPresses)
    } catch { }
    if ($mutex) {
        if ($ownsMutex) { try { $mutex.ReleaseMutex() } catch { } }
        $mutex.Dispose()
    }
}
exit $exitCode
