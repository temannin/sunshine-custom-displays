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
      - Esc keys from Sunshine's virtual keyboard (libvirtualhid) come from a software device, which
        is recognised the first time it sends a key and ignored.
    Presses are counted per physical keyboard, whichever of its HID collections reports them. Three
    presses of Esc on one keyboard within -WindowSeconds, with no other key pressed on that keyboard
    in between (held-down repeats don't count), run Disconnect-VirtualDisplay.ps1, which
    turns the virtual display off and restores the layout saved when the stream started. Esc still
    reaches the app in the foreground as usual.

    The listener exits by itself when the saved state goes away (the session ended or the displays
    were restored), when its record in the state directory is removed or names another listener,
    and after -MaxHours. If the restore fails, it keeps the state and listens again for a retry.
    Every step goes to the shared log file, including every Esc event (up to 500) with the keyboard,
    its codes and what the event did to the count, and every 30 s a count of the other key events
    per keyboard. -LogKeyEvents also logs the first 50 key events of every kind.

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
    [string]$MonitorIdPattern = 'MTT1337',
    # Also log the first 50 key events of every kind (by default only Esc events are logged one by
    # one, and other keys are counted per keyboard).
    [switch]$LogKeyEvents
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
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

namespace SunshineVdd
{
    public class EscTrigger
    {
        public IntPtr Device;
        public string DeviceName;
        public string Description;
    }

    // A keyboard as Raw Input reports it (often one HID collection of a physical device) and the
    // PnP devices above it.
    public class EscKeyboard
    {
        public string DeviceName = "";     // \\?\HID#VID_...#...#{884b96c3-...}
        public string InstanceId = "";     // HID\VID_...\...
        public string Name = "";
        public string[] Parents = new string[0]; // the instance ID first, then its parents up to the root
        // The device whose presses are counted together: the first device above the HID collections
        // and USB interfaces (one physical keyboard or receiver), so that all of its collections share
        // one count.
        public string PhysicalDevice = "";
        public string Software;            // the first ROOT\ or SWD\ device above it; null for a local keyboard
        public string Error;               // why it couldn't be identified, if it couldn't
        public bool Announced;

        public bool IsLocal { get { return Software == null; } }

        public string Label { get { return InstanceId.Length > 0 ? InstanceId : "keyboard " + DeviceName; } }

        public string Describe()
        {
            string text = InstanceId.Length > 0 ? (Name.Length > 0 ? Name : "keyboard") + " [" + InstanceId + "]" : "keyboard " + DeviceName;
            if (Software != null) return text + " (software device below " + Software + ")";
            if (Error != null) return text + " (could not identify it: " + Error + "; counts as a local keyboard)";
            if (PhysicalDevice != InstanceId) return text + " (local keyboard, part of " + PhysicalDevice + ")";
            return text + " (local keyboard)";
        }
    }

    // Reads the PnP device tree through cfgmgr32, which takes microseconds per device. (Get-PnpDevice
    // and Get-PnpDeviceProperty take about half a second per call.)
    public static class DeviceTree
    {
        [DllImport("cfgmgr32.dll", CharSet = CharSet.Unicode, EntryPoint = "CM_Locate_DevNodeW")]
        static extern int CM_Locate_DevNode(out uint devInst, string deviceId, uint flags);

        [DllImport("cfgmgr32.dll")]
        static extern int CM_Get_Parent(out uint parent, uint devInst, uint flags);

        [DllImport("cfgmgr32.dll", CharSet = CharSet.Unicode, EntryPoint = "CM_Get_Device_IDW")]
        static extern int CM_Get_Device_ID(uint devInst, StringBuilder buffer, int bufferLen, uint flags);

        [DllImport("cfgmgr32.dll", CharSet = CharSet.Unicode, EntryPoint = "CM_Get_DevNode_Registry_PropertyW")]
        static extern int CM_Get_DevNode_Registry_Property(uint devInst, uint property, out uint regType, byte[] buffer, ref uint length, uint flags);

        const int CR_SUCCESS = 0;
        const uint CM_DRP_DEVICEDESC = 0x01;
        const uint CM_DRP_FRIENDLYNAME = 0x0D;

        static readonly Regex NamePattern = new Regex(@"^\\\\[?.]\\(.+)#\{[0-9A-Fa-f-]+\}$");
        static readonly Regex SoftwarePattern = new Regex(@"^(ROOT|SWD)\\", RegexOptions.IgnoreCase);
        static readonly Regex AcpiRootPattern = new Regex(@"^ROOT\\ACPI_HAL\\", RegexOptions.IgnoreCase);
        static readonly Regex FunctionPattern = new Regex(@"^HID\\|&MI_[0-9A-F]{2}", RegexOptions.IgnoreCase);

        // PnP instance ID (HID\VID_046D&PID_C31C\7&2A...) from a Raw Input device name
        // (\\?\HID#VID_046D&PID_C31C#7&2A...#{884b96c3-56ef-11d1-bc8c-00a0c91405dd}), or "".
        public static string InstanceIdFromName(string deviceName)
        {
            Match m = NamePattern.Match(deviceName ?? "");
            return m.Success ? m.Groups[1].Value.Replace('#', '\\') : "";
        }

        // Every keyboard sits at the end of a chain of parent devices. A software keyboard (Sunshine's
        // libvirtualhid keyboard below ROOT\LIBVIRTUALHID, or any other virtual HID driver) descends
        // from a root-enumerated (ROOT\...) or software (SWD\...) device. A physical one descends from
        // a bus (USB, Bluetooth, PS/2 or I2C through ACPI), which only leads back to the ACPI root
        // ROOT\ACPI_HAL\0000. A keyboard that can't be identified counts as local: locking out the
        // person at the PC is worse than a false trigger.
        public static void Classify(EscKeyboard keyboard, IList<string> chain)
        {
            List<string> ids = new List<string>(chain);
            keyboard.Parents = ids.ToArray();
            keyboard.Software = null;
            foreach (string id in ids)
            {
                if (SoftwarePattern.IsMatch(id) && !AcpiRootPattern.IsMatch(id)) { keyboard.Software = id; break; }
            }
            if (keyboard.Software == null && keyboard.Error == null && ids.Count < 2) keyboard.Error = "no parent device found";
            keyboard.PhysicalDevice = ids.Count > 0 ? ids[0] : keyboard.DeviceName;
            foreach (string id in ids)
            {
                if (!FunctionPattern.IsMatch(id)) { keyboard.PhysicalDevice = id; break; }
            }
        }

        // Never throws.
        public static EscKeyboard Resolve(string deviceName)
        {
            EscKeyboard keyboard = new EscKeyboard();
            keyboard.DeviceName = deviceName ?? "";
            keyboard.InstanceId = InstanceIdFromName(keyboard.DeviceName);
            List<string> chain = new List<string>();
            if (keyboard.InstanceId.Length == 0)
            {
                keyboard.Error = "device name not recognised";
            }
            else
            {
                chain.Add(keyboard.InstanceId);
                try
                {
                    uint node;
                    int cr = CM_Locate_DevNode(out node, keyboard.InstanceId, 0);
                    if (cr != CR_SUCCESS)
                    {
                        keyboard.Error = "device not found (CONFIGRET " + cr + ")";
                    }
                    else
                    {
                        keyboard.Name = GetName(node);
                        for (int i = 0; i < 16; i++)
                        {
                            uint parent;
                            if (CM_Get_Parent(out parent, node, 0) != CR_SUCCESS) break;
                            string id = GetId(parent);
                            if (id.Length == 0 || id.StartsWith(@"HTREE\ROOT", StringComparison.OrdinalIgnoreCase)) break;
                            chain.Add(id);
                            node = parent;
                        }
                    }
                }
                catch (Exception e)
                {
                    keyboard.Error = e.Message;
                }
            }
            try { Classify(keyboard, chain); }
            catch (Exception e) { keyboard.Error = e.Message; keyboard.Software = null; keyboard.PhysicalDevice = keyboard.DeviceName; }
            return keyboard;
        }

        static string GetId(uint node)
        {
            StringBuilder buffer = new StringBuilder(512);
            return CM_Get_Device_ID(node, buffer, buffer.Capacity, 0) == CR_SUCCESS ? buffer.ToString() : "";
        }

        static string GetName(uint node)
        {
            string name = GetString(node, CM_DRP_FRIENDLYNAME);
            if (name.Length == 0) name = GetString(node, CM_DRP_DEVICEDESC);
            // DeviceDesc can be an indirect string: @keyboard.inf,%hid.keyboarddevice%;HID Keyboard Device
            if (name.StartsWith("@") && name.IndexOf(';') >= 0) name = name.Substring(name.LastIndexOf(';') + 1);
            return name;
        }

        static string GetString(uint node, uint property)
        {
            byte[] buffer = new byte[1024];
            uint length = (uint)buffer.Length;
            uint type;
            if (CM_Get_DevNode_Registry_Property(node, property, out type, buffer, ref length, 0) != CR_SUCCESS) return "";
            return Encoding.Unicode.GetString(buffer, 0, (int)Math.Min(length, (uint)buffer.Length)).TrimEnd('\0');
        }
    }

    // Counts Esc presses per physical keyboard through Raw Input (RIDEV_INPUTSINK, so input arrives
    // whichever window has the focus) on a hidden window owned by a background thread. Input injected
    // with SendInput has no device (hDevice == 0) and is never counted, nor is input from software
    // keyboards. Esc is not swallowed.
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

        class PhysicalState
        {
            public readonly List<uint> Presses = new List<uint>();
            public bool EscDown;
            public bool SeenEsc;
            public int ResetFrom; // the Esc count another key press reset since the last Esc press
            public uint LastEsc;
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
        const ushort RI_KEY_E1 = 0x04;
        const ushort VK_ESCAPE = 0x1B;
        const ushort SCANCODE_ESCAPE = 0x01;
        const ushort KEYBOARD_OVERRUN_MAKE_CODE = 0xFF;
        const ushort VK_NONE = 0xFF;
        const int Required = 3;
        // A second Esc press without a release in between is auto-repeat if it follows the previous one
        // within this time (the longest Windows repeat delay is 1 s). After a longer gap the release was
        // lost (for example during a desktop switch) and it counts as a new press.
        const uint RepeatMs = 1100;
        // An Esc press this soon after the previous one on the same physical keyboard is the same key
        // press, reported again by another of its collections or by a bouncing switch.
        const uint DuplicateMs = 50;
        // Diagnostic log: Esc events up to a limit, and with LogAllKeys also the first key events of
        // the listener. Other key events are only counted per keyboard (TakeOtherKeySummary).
        const int MaxLoggedEvents = 50;
        const int MaxLoggedEsc = 500;

        static readonly object Sync = new object();
        static readonly Dictionary<string, PhysicalState> States = new Dictionary<string, PhysicalState>();
        static readonly Dictionary<IntPtr, EscKeyboard> Devices = new Dictionary<IntPtr, EscKeyboard>();
        static readonly List<string> PendingLog = new List<string>();
        static readonly Dictionary<string, int> OtherKeys = new Dictionary<string, int>();
        static readonly List<string> OtherKeyOrder = new List<string>();
        static WndProcDelegate wndProc;
        static Thread worker;
        static uint workerThreadId;
        static ManualResetEvent started;
        static string startError;
        static uint windowMs = 1500;
        static uint startTick;
        static int loggedEsc;
        static bool eventLimitLogged;
        static bool escLimitLogged;
        static EscTrigger trigger;

        // Set when one keyboard produced three Esc presses within the window. TakeTrigger resets it.
        public static readonly ManualResetEvent Triggered = new ManualResetEvent(false);

        // Key events received, and Esc presses seen: from keyboards that count, injected (no device),
        // and from software keyboards.
        public static int KeyEvents;
        public static int CountedPresses;
        public static int InjectedPresses;
        public static int IgnoredPresses;

        // Also log the first MaxLoggedEvents key events of every kind, not only Esc events (-LogKeyEvents).
        public static bool LogAllKeys;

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
                States.Clear();
                trigger = null;
                Triggered.Reset();
                startTick = unchecked((uint)Environment.TickCount);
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

        // Returns and clears the log lines written by the input thread.
        public static string[] TakeLog()
        {
            lock (Sync)
            {
                string[] lines = PendingLog.ToArray();
                PendingLog.Clear();
                return lines;
            }
        }

        // Returns how many key events other than Esc arrived since the last call, per keyboard, and
        // clears the counts; null if there were none.
        public static string TakeOtherKeySummary()
        {
            lock (Sync)
            {
                if (OtherKeyOrder.Count == 0) return null;
                int total = 0;
                List<string> parts = new List<string>();
                foreach (string label in OtherKeyOrder)
                {
                    total += OtherKeys[label];
                    parts.Add(OtherKeys[label] + " from " + label);
                }
                OtherKeys.Clear();
                OtherKeyOrder.Clear();
                return total + " other key events (" + string.Join(", ", parts.ToArray()) + ")";
            }
        }

        // Describes every keyboard Raw Input knows about that hasn't been described yet.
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
                    if (d.dwType != RIM_TYPEKEYBOARD) continue;
                    lock (Sync)
                    {
                        EscKeyboard kb = Lookup(d.hDevice);
                        if (kb.Announced) continue;
                        kb.Announced = true;
                        result.Add(kb.Describe());
                    }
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

        // Call with Sync held.
        static EscKeyboard Lookup(IntPtr device)
        {
            EscKeyboard kb;
            if (!Devices.TryGetValue(device, out kb))
            {
                kb = DeviceTree.Resolve(GetDeviceName(device));
                if (kb.PhysicalDevice.Length == 0) kb.PhysicalDevice = "device 0x" + device.ToInt64().ToString("X");
                Devices[device] = kb;
            }
            return kb;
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
                uint message = (uint)Marshal.ReadInt32(buffer, k + 8);
                OnKey(device, makeCode, flags, vkey, message, unchecked((uint)Environment.TickCount));
            }
            finally
            {
                Marshal.FreeHGlobal(buffer);
            }
        }

        // Esc by its virtual key, or by its scan code: some keyboard collections report VKey 0xFF
        // (no virtual key) or another value with scan code 0x01.
        static bool IsEscape(ushort makeCode, ushort flags, ushort vkey)
        {
            return vkey == VK_ESCAPE || (makeCode == SCANCODE_ESCAPE && (flags & (RI_KEY_E0 | RI_KEY_E1)) == 0);
        }

        // Reports with no key in them (keyboard overrun, or no scan code and no virtual key), which
        // some keyboards send between real key presses. They don't break an Esc sequence.
        static bool IsNoKey(ushort makeCode, ushort vkey)
        {
            return makeCode == 0 || makeCode == KEYBOARD_OVERRUN_MAKE_CODE || vkey == 0 || vkey == VK_NONE;
        }

        // Keys that type text. Their codes are not written to the log.
        static bool IsTypingKey(ushort vkey)
        {
            return vkey == 0x20 || (vkey >= 0x30 && vkey <= 0x39) || (vkey >= 0x41 && vkey <= 0x5A) ||
                (vkey >= 0x60 && vkey <= 0x6F) || (vkey >= 0xBA && vkey <= 0xC0) || (vkey >= 0xDB && vkey <= 0xDF) || vkey == 0xE2;
        }

        static void OnKey(IntPtr device, ushort makeCode, ushort flags, ushort vkey, uint message, uint now)
        {
            lock (Sync)
            {
                KeyEvents++;
                bool isEsc = IsEscape(makeCode, flags, vkey);
                bool isRelease = (flags & RI_KEY_BREAK) != 0;
                string label;
                string decision;
                if (device == IntPtr.Zero)
                {
                    label = "no device (injected with SendInput)";
                    if (isEsc && !isRelease) InjectedPresses++;
                    decision = "ignored: injected input";
                }
                else
                {
                    EscKeyboard kb = Lookup(device);
                    label = kb.Label;
                    if (!kb.Announced)
                    {
                        kb.Announced = true;
                        PendingLog.Add("keyboard: " + kb.Describe());
                    }
                    if (!kb.IsLocal)
                    {
                        if (isEsc && !isRelease) IgnoredPresses++;
                        decision = "ignored: software keyboard";
                    }
                    else
                    {
                        decision = Count(device, kb, isEsc, isRelease, makeCode, vkey, now);
                    }
                }
                LogKey(label, isEsc, isRelease, makeCode, flags, vkey, message, now, decision);
            }
        }

        // Call with Sync held. Returns what the event did, for the log.
        static string Count(IntPtr device, EscKeyboard kb, bool isEsc, bool isRelease, ushort makeCode, ushort vkey, uint now)
        {
            PhysicalState state;
            if (!States.TryGetValue(kb.PhysicalDevice, out state))
            {
                state = new PhysicalState();
                States[kb.PhysicalDevice] = state;
            }
            if (!isEsc)
            {
                if (IsNoKey(makeCode, vkey)) return "no key in this report: ignored";
                if (isRelease) return "another key released: ignored";
                // Another key on the same keyboard breaks the sequence.
                int had = state.Presses.Count;
                state.Presses.Clear();
                if (had > 0) state.ResetFrom = had;
                return had > 0 ? "another key pressed: Esc count reset from " + had + " to 0" : "another key pressed";
            }
            if (isRelease)
            {
                state.EscDown = false;
                return "Esc released";
            }
            string note = "";
            uint since = unchecked(now - state.LastEsc);
            if (state.EscDown && since <= RepeatMs)
            {
                state.LastEsc = now;
                return "Esc held down (auto-repeat): not counted";
            }
            if (state.SeenEsc && since <= DuplicateMs)
                return "Esc press reported again within " + DuplicateMs + " ms (another part of the same keyboard, or switch bounce): not counted";
            if (state.EscDown) note = " (no release seen since the previous Esc press, so this is a new press)";
            if (state.ResetFrom > 0) note += " (another key pressed on this keyboard reset the earlier count of " + state.ResetFrom + ")";
            state.ResetFrom = 0;
            state.EscDown = true;
            state.SeenEsc = true;
            state.LastEsc = now;
            CountedPresses++;
            uint window = windowMs;
            state.Presses.RemoveAll(delegate(uint t) { return unchecked(now - t) > window; });
            state.Presses.Add(now);
            if (state.Presses.Count >= Required)
            {
                if (trigger != null) return "Esc press counted; a restore is already pending" + note;
                state.Presses.Clear();
                EscTrigger fired = new EscTrigger();
                fired.Device = device;
                fired.DeviceName = kb.DeviceName;
                fired.Description = kb.Describe();
                trigger = fired;
                Triggered.Set();
                return "Esc press " + Required + " of " + Required + " within " + window + " ms: restoring" + note;
            }
            return "Esc press " + state.Presses.Count + " of " + Required + " within " + window + " ms" + note;
        }

        // Call with Sync held. Logs Esc events up to MaxLoggedEsc, and with LogAllKeys the first
        // MaxLoggedEvents key events of any kind. Other key events are counted per keyboard.
        static void LogKey(string label, bool isEsc, bool isRelease, ushort makeCode, ushort flags, ushort vkey, uint message, uint now, string decision)
        {
            if (!isEsc)
            {
                if (!(LogAllKeys && KeyEvents <= MaxLoggedEvents))
                {
                    if (LogAllKeys && !eventLimitLogged)
                    {
                        eventLimitLogged = true;
                        PendingLog.Add("key events: the first " + MaxLoggedEvents + " were logged; from now on only Esc events are");
                    }
                    int n;
                    if (!OtherKeys.TryGetValue(label, out n)) OtherKeyOrder.Add(label);
                    OtherKeys[label] = n + 1;
                    return;
                }
            }
            else if (loggedEsc >= MaxLoggedEsc)
            {
                if (!escLimitLogged)
                {
                    escLimitLogged = true;
                    PendingLog.Add("key events: " + MaxLoggedEsc + " Esc events were logged; no more are");
                }
                return;
            }
            else
            {
                loggedEsc++;
            }
            string key;
            if (!isEsc && IsTypingKey(vkey))
                key = "a typing key " + (isRelease ? "up" : "down") + " (codes not logged)";
            else
                key = string.Format("{0} {1}, make 0x{2:X2} flags 0x{3:X} vkey 0x{4:X2} message 0x{5:X}",
                    isEsc ? "Esc" : "key", isRelease ? "up" : "down", makeCode, flags, vkey, message);
            PendingLog.Add(string.Format("key event {0} at +{1} ms from {2}: {3}: {4}",
                KeyEvents, unchecked(now - startTick), label, key, decision));
        }
    }
}
'@
}

function Write-ListenerLog {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Message, [string]$Level = 'INFO')
    Write-VddLog "Esc listener: $Message" $Level
}

# Writes the lines the input thread queued (keyboards seen for the first time and Esc events, up to
# 500) and, every 30 s or with -Summary, how many other key events each keyboard sent.
$lastSummary = Get-Date
function Write-KeyEventLog {
    param([switch]$Summary)
    try {
        foreach ($line in @([SunshineVdd.EscWatch]::TakeLog())) { Write-ListenerLog $line }
        if ($Summary -or ((Get-Date) - $script:lastSummary).TotalSeconds -ge 30) {
            $script:lastSummary = Get-Date
            $text = [SunshineVdd.EscWatch]::TakeOtherKeySummary()
            if ($text) { Write-ListenerLog "$text since the last count" }
        }
    } catch { }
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

    # Listen first: describing the keyboards must not delay it.
    [SunshineVdd.EscWatch]::LogAllKeys = [bool]$LogKeyEvents
    if ($LogKeyEvents) { Write-ListenerLog 'logging the first 50 key events of every kind (-LogKeyEvents)' }
    $err = [SunshineVdd.EscWatch]::Start([int]($WindowSeconds * 1000))
    if ($err) { throw "could not listen for keyboard input: $err" }
    Write-ListenerLog "listening: press Esc 3 times within $WindowSeconds s on a keyboard connected to this PC to restore the physical displays"
    try {
        foreach ($text in @([SunshineVdd.EscWatch]::ListKeyboards())) { Write-ListenerLog "keyboard: $text" }
    } catch { Write-ListenerLog "could not list the keyboards: $($_.Exception.Message)" 'WARN' }

    while ($true) {
        $fired = [SunshineVdd.EscWatch]::Triggered.WaitOne(1000)
        Write-KeyEventLog
        if ($fired) {
            $trigger = [SunshineVdd.EscWatch]::TakeTrigger()
            if (-not $trigger) { continue }
            Write-KeyEventLog -Summary
            Write-ListenerLog "Esc pressed 3 times within $WindowSeconds s on $($trigger.Description): restoring the physical displays" 'WARN'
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
    Write-KeyEventLog -Summary
    try {
        Write-ListenerLog ('stopped; key events: {0}, Esc presses counted: {1}, ignored as injected input: {2}, ignored from software keyboards: {3}' -f
            [SunshineVdd.EscWatch]::KeyEvents, [SunshineVdd.EscWatch]::CountedPresses, [SunshineVdd.EscWatch]::InjectedPresses, [SunshineVdd.EscWatch]::IgnoredPresses)
    } catch { }
    if ($mutex) {
        if ($ownsMutex) { try { $mutex.ReleaseMutex() } catch { } }
        $mutex.Dispose()
    }
}
exit $exitCode
