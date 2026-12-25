<#
.SYNOPSIS
    Mod: make scrolling from a trackpad on the client glide and bounce as it does on iPadOS.

.DESCRIPTION
    Off by default; enable it in mods.json. Moonlight sends a trackpad scroll only while the fingers
    are down, without the glide that follows, and Sunshine's virtual HID mouse, where it is used, rounds
    it to whole wheel notches. This mod starts a helper for the stream that takes the wheel and plays
    it back as smooth movement with a glide: in browsers as a two-finger swipe on a virtual precision
    touchpad, so that pages also bounce at their ends, and in other apps as a fine-grained wheel.
    Needs Windows 11.

    Settings in mods.json:
      speed    How far a swipe scrolls, 0.25 to 4. Default 1.
      glide    How long a flick keeps going, 0 to 3. 0 is Windows' own short glide. Default 1.6.
      touchpadApps  Programs, without .exe, that get touchpad swipes, which is what makes them bounce.
               Others get the same movement as a fine-grained wheel. Default msedge and chrome.
      clients  Names of the Moonlight clients to run it for, as paired in Sunshine. Case is ignored.
               Missing or empty = every client.
#>
param(
    # Run is internal: the helper process itself.
    [Parameter(Mandatory)][ValidateSet('Connect', 'Disconnect', 'Run')][string]$Phase,
    $Settings,
    [Parameter(Mandatory)][string]$StatePath,
    [double]$Speed = 1,
    [double]$Glide = 1.6,
    [string[]]$TouchpadApps = @()
)

$ErrorActionPreference = 'Stop'
$logPath = [IO.Path]::ChangeExtension($StatePath, '.log')

# Strict mode is on, so a setting that may be missing is looked up by name.
function Get-Setting([string]$Name) {
    if ($Settings -is [System.Management.Automation.PSCustomObject] -and $Settings.PSObject.Properties[$Name]) {
        return $Settings.PSObject.Properties[$Name].Value
    }
}

function Get-Number([string]$Name, [double]$Default, [double]$Min, [double]$Max) {
    $value = Get-Setting $Name
    if ($null -eq $value) { return $Default }
    $number = 0.0
    $text = [Convert]::ToString($value, [Globalization.CultureInfo]::InvariantCulture)
    if (-not [double]::TryParse($text, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$number) -or
        -not ($number -ge $Min -and $number -le $Max)) {
        throw "$Name must be a number from $Min to $Max, not '$value'"
    }
    return $number
}

# The start time is compared too, so that another process that got the same PID is never stopped.
function Stop-Helper {
    if (-not (Test-Path -LiteralPath $StatePath)) { return }
    $record = $null
    try { $record = [IO.File]::ReadAllText($StatePath) | ConvertFrom-Json } catch { }
    if ($record) {
        $process = Get-Process -Id $record.Pid -ErrorAction SilentlyContinue
        if ($process -and "$($process.StartTime.Ticks)" -eq $record.StartTicks) {
            Stop-Process -InputObject $process -Force
            [void]$process.WaitForExit(3000)
            Write-Output 'Smooth scrolling stopped'
        }
    }
    Remove-Item -LiteralPath $StatePath -Force
}

if ($Phase -ne 'Run') {
    # On connect, this stops the helper of a session whose undo never ran.
    Stop-Helper
    if ($Phase -eq 'Disconnect') { return }

    $clients = @(Get-Setting 'clients' | Where-Object { $_ })
    if ($clients.Count -gt 0 -and $clients -notcontains $env:SUNSHINE_CLIENT_NAME) {
        Write-Output "Skipped, client '$($env:SUNSHINE_CLIENT_NAME)' is not in its clients list"
        return
    }
    $Speed = Get-Number 'speed' 1 0.25 4
    $Glide = Get-Number 'glide' 1.6 0 3
    $touchpadApps = @('msedge', 'chrome')
    if ($null -ne (Get-Setting 'touchpadApps')) { $touchpadApps = @(Get-Setting 'touchpadApps' | Where-Object { $_ }) }
    if ([Environment]::OSVersion.Version.Build -lt 22000) { throw 'it needs Windows 11' }

    $invariant = [Globalization.CultureInfo]::InvariantCulture
    $quote = { param($Text) "'" + ($Text -replace "'", "''") + "'" }
    $command = '& {0} -Phase Run -StatePath {1} -Speed {2} -Glide {3}' -f (& $quote $PSCommandPath), (& $quote $StatePath),
        $Speed.ToString($invariant), $Glide.ToString($invariant)
    if ($touchpadApps.Count -gt 0) { $command += ' -TouchpadApps ' + (@($touchpadApps | ForEach-Object { & $quote $_ }) -join ',') }
    $start = New-Object Diagnostics.ProcessStartInfo
    $start.FileName = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $start.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand ' +
        [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $process = [Diagnostics.Process]::Start($start)
    try {
        $record = [pscustomobject]@{ Pid = $process.Id; StartTicks = "$($process.StartTime.Ticks)" }
        [IO.File]::WriteAllText($StatePath, ($record | ConvertTo-Json), (New-Object System.Text.UTF8Encoding($false)))
    } catch {
        # Without a record nothing could stop it, so don't leave it running.
        try { $process.Kill() } catch { }
        throw
    }
    Write-Output "Smooth scrolling started (pid $($process.Id), speed $Speed, glide $Glide); its log is $logPath"
    return
}

# ----- the helper -----
$source = @'
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;

namespace SunshineVddMods {
    // Turns wheel notches into finger movement. Knows nothing about Windows, so it can be tested alone.
    // Distances are in wheel units (120 = one notch), times in ms.
    public sealed class ScrollMotion {
        public interface IOutput {
            bool Down();                     // true if the output finishes a glide by itself
            void Move(double x, double y);   // total distance since Down
            void Up();
            void Wheel(int x, int y);
        }
        struct Sample { public double T, X, Y; }

        const double Window = 100;       // speed is measured over this long
        const double QuickGap = 90;      // notches closer together than this make a swipe
        const double MinFlick = 0.7;     // units per ms; slower swipes end without a glide
        const double GlideTime = 325;    // time constant at glide 1
        // Below this the fingers lift and Windows' own glide finishes. That one brakes hard, so lifting early
        // feels like a sudden stop; but a page only springs back from its end once they have lifted.
        const double GlideEnd = 0.6;
        const double MaxSpeed = 40;
        readonly IOutput output;
        readonly double speed, glide;
        readonly List<Sample> samples = new List<Sample>();
        bool down, gliding, finishes;
        double posX, posY, goalX, goalY, velX, velY;
        double restX, restY;             // still to be sent as wheel movement
        double lastInput = double.NegativeInfinity, lastTick;

        public ScrollMotion(IOutput output, double speed, double glide) {
            this.output = output; this.speed = speed; this.glide = glide;
        }
        public bool Active { get { return down || restX != 0 || restY != 0; } }

        public void Input(double now, double x, double y) {
            x *= speed; y *= speed;
            double gap = now - lastInput;
            if (!Active) lastTick = now;
            // Scrolling again takes hold of a page that is still gliding, like putting the fingers back.
            if (gliding) { gliding = false; samples.Clear(); goalX = posX; goalY = posY; velX = velY = 0; }
            if (gap > 2 * Window || x * velX < 0 || y * velY < 0) samples.Clear();
            samples.Add(new Sample { T = now, X = x, Y = y });
            samples.RemoveAll(delegate(Sample s) { return now - s.T > Window; });
            lastInput = now;
            if (!down && gap > QuickGap) {
                // A lone notch is too short for Windows to see as a swipe.
                restX += x; restY += y;
                return;
            }
            if (!down) {
                down = true;
                posX = posY = velX = velY = 0;
                goalX = restX; goalY = restY;
                restX = restY = 0;
                finishes = output.Down();
            }
            // Turning around starts from where the fingers are.
            if (x * velX < 0) goalX = posX;
            if (y * velY < 0) goalY = posY;
            goalX += x; goalY += y;
            Measure();
        }

        void Measure() {
            double sumX = 0, sumY = 0, span = lastInput - samples[0].T;
            // The first sample only marks the start, unless there is nothing else to go by.
            for (int i = span > 0 ? 1 : 0; i < samples.Count; i++) { sumX += samples[i].X; sumY += samples[i].Y; }
            span = Math.Max(span, 16);
            velX = Limit(sumX / span); velY = Limit(sumY / span);
        }
        static double Limit(double v) { return Math.Max(-MaxSpeed, Math.Min(MaxSpeed, v)); }

        // Stops a glide, like a tap on a page that is moving.
        public void Stop() {
            restX = restY = 0;
            if (down && gliding) Release();
        }
        void Release() { down = gliding = false; samples.Clear(); output.Up(); }

        public void Tick(double now) {
            double dt = Math.Min(now - lastTick, 50);
            lastTick = now;
            if (dt <= 0) return;
            if (restX != 0 || restY != 0) {
                int x = Portion(ref restX, dt), y = Portion(ref restY, dt);
                if (x != 0 || y != 0) output.Wheel(x, y);
            }
            if (!down) return;
            if (gliding) {
                double keep = Math.Exp(-dt / (GlideTime * glide));
                velX *= keep; velY *= keep;
                posX += velX * dt; posY += velY * dt;
                output.Move(posX, posY);
                if (Math.Abs(velX) + Math.Abs(velY) < (finishes ? GlideEnd : 0.05)) Release();
                return;
            }
            double idle = now - lastInput;
            double interval = samples.Count > 1 ? (lastInput - samples[0].T) / (samples.Count - 1) : QuickGap;
            // Waits for the notches only while they still come, so that a flick lifts at full speed.
            bool wait = idle < 1.5 * interval;
            posX = Follow(posX, goalX, velX, dt, wait); posY = Follow(posY, goalY, velY, dt, wait);
            output.Move(posX, posY);

            if (idle < Math.Max(50, Math.Min(120, 2.5 * interval))) return;
            // The client doesn't say when the fingers lift; a gap in a quick swipe means they did.
            if (Math.Abs(velX) + Math.Abs(velY) >= MinFlick) {
                if (glide > 0 && Math.Abs(velX) + Math.Abs(velY) > (finishes ? GlideEnd : 0)) gliding = true; else Release();
                return;
            }
            velX = velY = 0;
            if (idle > 250) Release();
        }

        // Moves at the measured speed and closes the distance to the goal, never going backwards.
        static double Follow(double pos, double goal, double velocity, double dt, bool wait) {
            double behind = goal - pos;
            double step = velocity * dt;
            if (behind * velocity >= 0) step += behind * (1 - Math.Exp(-dt / 60));
            else if (wait) step *= Math.Max(0, 1 - Math.Abs(behind) / 160);
            return pos + step;
        }
        static int Portion(ref double rest, double dt) {
            if (rest == 0) return 0;
            double part = rest * (1 - Math.Exp(-dt / 35));
            int whole = (int)(part + Math.Sign(rest) * 0.999);
            // Whole notches are left to real mice; see WheelHost.
            whole = Math.Max(-119, Math.Min(119, whole));
            rest -= whole;
            if (Math.Abs(rest) < 1) rest = 0;
            return whole;
        }
    }

    // Receives the wheel, and swipes on the virtual touchpad.
    //
    // A low-level hook sees every wheel event and can hold it back, but not tell where it came from, and
    // the swipes come through it too. Raw Input names the device but can't hold anything back. So the
    // hook holds back whole notches, and Raw Input decides what each one was:
    //   a device           a mouse, Sunshine's virtual one included: becomes a swipe
    //   no device          part of a swipe that happened to be a whole notch: sent on
    // Events injected with SendInput, Sunshine's other way to scroll, are marked in the hook itself.
    public sealed class WheelHost : NativeWindow, ScrollMotion.IOutput, IDisposable {
        [StructLayout(LayoutKind.Sequential)] struct Point { public int X, Y; }
        [StructLayout(LayoutKind.Sequential)] struct PointerInfo {
            public uint Type, Id, Frame, Flags; public IntPtr Source, Window;
            public Point Pixel, Himetric, PixelRaw, HimetricRaw;
            public uint Time, History; public int Data; public uint Keys; public ulong Counter; public uint Button;
        }
        [StructLayout(LayoutKind.Sequential)] struct TouchInfo {
            public uint Type; public PointerInfo Pointer; public uint Flags, Mask;
            public int C0, C1, C2, C3, R0, R1, R2, R3; public uint Orientation, Pressure;
        }
        [StructLayout(LayoutKind.Sequential)] struct DeviceParams {
            public uint Type, MaxCount, Feedback; public IntPtr Monitor; public uint Width, Height, Options;
        }
        [StructLayout(LayoutKind.Sequential)] struct RawDevice { public ushort Page, Usage; public uint Flags; public IntPtr Window; }
        [StructLayout(LayoutKind.Sequential)] struct MouseInput {
            public ulong Type; public int X, Y, Data; public uint Flags, Time; public IntPtr Extra;   // 64-bit layout
        }
        [StructLayout(LayoutKind.Sequential)] struct HookData { public Point At; public int Data; public uint Flags, Time; public IntPtr Extra; }
        delegate IntPtr HookProc(int code, IntPtr message, IntPtr data);

        [DllImport("user32.dll", SetLastError = true)] static extern IntPtr CreateSyntheticPointerDevice2(ref DeviceParams p);
        [DllImport("user32.dll", SetLastError = true)] static extern bool InjectSyntheticPointerInput(IntPtr device, [In] TouchInfo[] info, uint count);
        [DllImport("user32.dll")] static extern void DestroySyntheticPointerDevice(IntPtr device);
        [DllImport("user32.dll", SetLastError = true)] static extern IntPtr SetWindowsHookEx(int id, HookProc proc, IntPtr module, uint thread);
        [DllImport("user32.dll")] static extern bool UnhookWindowsHookEx(IntPtr hook);
        [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr hook, int code, IntPtr message, IntPtr data);
        [DllImport("user32.dll", SetLastError = true)] static extern bool RegisterRawInputDevices(RawDevice[] devices, uint count, uint size);
        [DllImport("user32.dll")] static extern uint GetRawInputData(IntPtr input, uint command, byte[] data, ref uint size, uint header);
        [DllImport("user32.dll", SetLastError = true)] static extern uint SendInput(uint count, MouseInput[] input, int size);
        [DllImport("user32.dll")] static extern short GetAsyncKeyState(int key);
        [DllImport("user32.dll")] static extern uint GetDpiForSystem();
        [DllImport("user32.dll")] static extern bool GetCursorPos(out Point p);
        [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(Point p);
        [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);
        [DllImport("winmm.dll")] static extern uint timeBeginPeriod(uint ms);
        [DllImport("winmm.dll")] static extern uint timeEndPeriod(uint ms);

        const int WheelMessage = 0x20A, HWheelMessage = 0x20E;
        // Measured: what a browser scrolls for 1/100 mm of finger movement in an ordinary swipe, in pixels
        // at 100% scaling. It scrolls further for faster ones.
        const double PixelsPerHimetric = 0.134;
        const double PixelsPerNotch = 100;        // what a browser scrolls for a notch of a real wheel
        const int PadSize = 100000, Centre = PadSize / 2;
        static readonly IntPtr Mark = new IntPtr(0x53565343);

        readonly Stopwatch clock = Stopwatch.StartNew();
        // Injecting a swipe can wait for the hook, so the hook must never wait for the thread that injects:
        // it only adds work here, and that thread does everything else.
        readonly ConcurrentQueue<Action> work = new ConcurrentQueue<Action>();
        readonly AutoResetEvent wake = new AutoResetEvent(false);
        readonly HookProc proc;
        readonly string logPath;
        readonly double direction, himetricPerUnit, loneNotch;
        readonly ScrollMotion motion;
        IntPtr hook, pad;
        readonly HashSet<string> touchpadApps;
        bool touching;                   // this swipe uses the touchpad, not the wheel
        double restX, restY;
        Thread thread;
        volatile bool stopping;
        double originX, originY, lastX, lastY;
        uint padTime;
        long downAt;
        // Only touched on the hook's thread.
        bool rawWorks, off;
        int heldBack, injectedHeld, logged;
        double heldSince;
        public int Notches, Swipes;

        public WheelHost(double speed, double glide, bool reversed, string[] touchpadApps, string logPath) {
            this.touchpadApps = new HashSet<string>(touchpadApps, StringComparer.OrdinalIgnoreCase);
            this.logPath = logPath;
            direction = reversed ? -1 : 1;
            // Moonlight sends 20 notches for a swipe over the whole height of the screen. On iPadOS the page
            // stays under the fingers, so a notch should scroll a twentieth of it.
            double notchPixels = Screen.PrimaryScreen.Bounds.Height * 96.0 / GetDpiForSystem() / 20;
            himetricPerUnit = notchPixels / PixelsPerHimetric / 120;
            loneNotch = Math.Min(1, notchPixels / PixelsPerNotch);
            motion = new ScrollMotion(this, speed, glide);
            var p = new DeviceParams { Type = 5, MaxCount = 5, Feedback = 3, Width = PadSize, Height = PadSize, Options = 3 };
            pad = CreateSyntheticPointerDevice2(ref p);
            if (pad == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error(), "Could not create the virtual touchpad");
            CreateHandle(new CreateParams());
            var raw = new[] { new RawDevice { Page = 1, Usage = 2, Flags = 0x100, Window = Handle } };
            if (!RegisterRawInputDevices(raw, 1, (uint)Marshal.SizeOf(typeof(RawDevice)))) throw new Win32Exception(Marshal.GetLastWin32Error(), "Could not listen to the mouse");
            proc = OnHook;
            hook = SetWindowsHookEx(14, proc, IntPtr.Zero, 0);
            if (hook == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error(), "Could not hook the wheel");
            timeBeginPeriod(1);
            thread = new Thread(Run) { IsBackground = true, Priority = ThreadPriority.AboveNormal };
            thread.Start();
        }

        public void Log(string text) {
            try { File.AppendAllText(logPath, DateTime.Now.ToString("HH:mm:ss.fff ") + text + Environment.NewLine); } catch { }
        }
        double Now { get { return clock.Elapsed.TotalMilliseconds; } }
        // Ctrl+wheel zooms and Shift+wheel scrolls sideways; those stay as they are.
        static bool Modified() { return GetAsyncKeyState(0x10) < 0 || GetAsyncKeyState(0x11) < 0 || GetAsyncKeyState(0x12) < 0; }

        IntPtr OnHook(int code, IntPtr message, IntPtr data) {
            if (code >= 0 && !off) {
                int m = (int)message;
                if (m == 0x201 || m == 0x204 || m == 0x207) Do(motion.Stop);
                else if (m == WheelMessage || m == HWheelMessage) {
                    var d = (HookData)Marshal.PtrToStructure(data, typeof(HookData));
                    if (Hold(d, m == HWheelMessage)) return new IntPtr(1);
                }
            }
            return CallNextHookEx(IntPtr.Zero, code, message, data);
        }

        bool Hold(HookData d, bool sideways) {
            int delta = (short)(d.Data >> 16);
            if (delta == 0 || d.Extra == Mark || Modified()) return false;
            if ((d.Flags & 1) != 0) {
                injectedHeld++;
                Feed(delta, sideways);
                return true;
            }
            // Nothing is held back until Raw Input is known to deliver what the hook sees.
            if (delta % 120 != 0 || !rawWorks) return false;
            if (heldBack++ == 0) heldSince = Now;
            else if (Now - heldSince > 1000) {
                off = true;
                Log("Stopped: the wheel no longer arrives through Raw Input");
                return false;
            }
            return true;
        }

        void Do(Action action) { work.Enqueue(action); wake.Set(); }

        void Feed(int delta, bool sideways) {
            Notches++;
            double now = Now;
            Do(delegate { motion.Input(now, sideways ? delta : 0, sideways ? 0 : delta); });
        }

        protected override void WndProc(ref Message m) {
            if (m.Msg == 0xFF && !off) OnRaw(m.LParam);
            base.WndProc(ref m);
        }

        void OnRaw(IntPtr handle) {
            var b = new byte[128];
            uint size = (uint)b.Length;
            uint read = GetRawInputData(handle, 0x10000003, b, ref size, 24);
            if (read == uint.MaxValue || read < 48) return;
            int buttons = BitConverter.ToUInt16(b, 28);
            if ((buttons & 0xC00) == 0) return;
            bool sideways = (buttons & 0x800) != 0;
            int delta = BitConverter.ToInt16(b, 30);
            bool device = BitConverter.ToInt64(b, 8) != 0;
            if (logged < 40) { logged++; string line = "Wheel " + delta + (sideways ? " sideways" : "") + (device ? " from a mouse" : " without a device"); Do(delegate { Log(line); }); }
            bool worked = rawWorks;
            if (device) rawWorks = true;
            if (BitConverter.ToUInt32(b, 44) == (uint)Mark.ToInt64()) return;
            if (!device && injectedHeld > 0) { injectedHeld--; return; }
            if (delta % 120 != 0 || Modified()) return;
            if (heldBack == 0) return;   // the hook let it through
            heldBack--;
            heldSince = Now;
            if (device && worked) Feed(delta, sideways);
            else Do(delegate { SendWheel(delta, sideways); });
        }

        void Run() {
            while (!stopping) {
                try {
                    Action action;
                    while (work.TryDequeue(out action)) action();
                    motion.Tick(Now);
                } catch (Exception e) { Log("Error: " + e.Message); }
                if (motion.Active) Thread.Sleep(7); else wake.WaitOne();
            }
        }

        // ----- ScrollMotion.IOutput, only on the thread that runs Run -----
        // Only listed apps get swipes. Others see them as a wheel, so they gain nothing from them, and
        // injecting swipes there while the hook holds events back has hung inside Windows.
        bool TouchpadApp() {
            Point at; uint id;
            if (touchpadApps.Count == 0 || !GetCursorPos(out at)) return false;
            GetWindowThreadProcessId(WindowFromPoint(at), out id);
            try { using (var p = Process.GetProcessById((int)id)) return touchpadApps.Contains(p.ProcessName); } catch { return false; }
        }

        public bool Down() {
            Swipes++;
            lastX = lastY = 0;
            touching = TouchpadApp();
            if (!touching) return false;
            originX = originY = Centre;
            downAt = clock.ElapsedMilliseconds;
            padTime = 1;
            Touch(Centre, Centre, true);
            return true;
        }
        public void Move(double x, double y) {
            double dx = x - lastX, dy = y - lastY;
            lastX = x; lastY = y;
            if (!touching) { SendParts(dx, dy); return; }
            // Fingers and page move together, up and down; the wheel counts sideways the other way round.
            double fx = originX - direction * x * himetricPerUnit, fy = originY + direction * y * himetricPerUnit;
            if (fx < 4000 || fx > PadSize - 8000 || fy < 4000 || fy > PadSize - 4000) {
                // At the edge of the pad: lift and carry on from the middle.
                Touch(Clamp(fx), Clamp(fy), false);
                originX += Centre - fx; originY += Centre - fy;
                fx = fy = Centre;
            }
            Touch(fx, fy, true);
        }
        public void Up() {
            if (!touching) return;
            touching = false;
            double fx = originX - direction * lastX * himetricPerUnit, fy = originY + direction * lastY * himetricPerUnit;
            Touch(Clamp(fx), Clamp(fy), false);
        }
        public void Wheel(int x, int y) {
            // A browser scrolls further for a wheel notch than for the same distance in a swipe.
            double scale = TouchpadApp() ? loneNotch : 1;
            SendParts(x * scale, y * scale);
        }
        void SendParts(double x, double y) {
            restX += x; restY += y;
            int wholeX = (int)restX, wholeY = (int)restY;
            restX -= wholeX; restY -= wholeY;
            if (wholeY != 0) SendWheel(wholeY, false);
            if (wholeX != 0) SendWheel(wholeX, true);
        }
        static double Clamp(double v) { return Math.Max(0, Math.Min(PadSize - 4000, v)); }

        void Touch(double x, double y, bool contact) {
            padTime = Math.Max(padTime + 1, (uint)(clock.ElapsedMilliseconds - downAt + 1));
            var info = new TouchInfo[2];
            for (int i = 0; i < 2; i++) {
                info[i].Type = info[i].Pointer.Type = 5;
                info[i].Pointer.Id = (uint)i;
                info[i].Pointer.Flags = contact ? 0x4006u : 0x4000u;
                info[i].Pointer.Himetric.X = (int)Math.Round(x) + i * 3000;
                info[i].Pointer.Himetric.Y = (int)Math.Round(y);
                info[i].Pointer.Time = padTime;
            }
            if (!InjectSyntheticPointerInput(pad, info, 2)) Log("Swipe failed: " + new Win32Exception(Marshal.GetLastWin32Error()).Message);
        }
        static void SendWheel(int delta, bool sideways) {
            var input = new[] { new MouseInput { Data = delta, Flags = sideways ? 0x1000u : 0x800u, Extra = Mark } };
            SendInput(1, input, Marshal.SizeOf(typeof(MouseInput)));
        }

        public void Dispose() {
            if (hook != IntPtr.Zero) { UnhookWindowsHookEx(hook); hook = IntPtr.Zero; }
            stopping = true; wake.Set();
            thread.Join(500);
            timeEndPeriod(1);
            if (pad != IntPtr.Zero) { DestroySyntheticPointerDevice(pad); pad = IntPtr.Zero; }
            DestroyHandle();
        }

        // Runs until the state file is gone, or 24 hours.
        public static void Run(string statePath, string logPath, double speed, double glide, bool reversed, string[] touchpadApps) {
            using (var host = new WheelHost(speed, glide, reversed, touchpadApps, logPath)) {
                host.Log("Ready: speed " + speed + ", glide " + glide + (reversed ? ", touchpad direction reversed" : ""));
                int missing = 0;
                var timer = new System.Windows.Forms.Timer { Interval = 2000 };
                timer.Tick += delegate {
                    missing = File.Exists(statePath) ? 0 : missing + 1;
                    if (missing >= 2 || host.off || host.clock.Elapsed.TotalHours > 24) Application.ExitThread();
                };
                timer.Start();
                Application.Run();
                host.Log("Stopped after " + host.Notches + " wheel events and " + host.Swipes + " swipes");
            }
        }
    }
}
'@

try {
    [IO.File]::WriteAllText($logPath, '')
    Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition $source
    # Windows' own touchpad settings apply to the virtual touchpad too.
    $touchpad = Get-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\PrecisionTouchPad' -ErrorAction SilentlyContinue
    $reversed = [bool]($touchpad -and $touchpad.PSObject.Properties['ScrollDirection'] -and $touchpad.ScrollDirection -ne 0)
    if ($touchpad -and $touchpad.PSObject.Properties['PanEnabled'] -and $touchpad.PanEnabled -eq 0) {
        throw 'Two-finger scrolling is turned off in the Windows touchpad settings'
    }
    [SunshineVddMods.WheelHost]::Run($StatePath, $logPath, $Speed, $Glide, $reversed, $TouchpadApps)
} catch {
    [IO.File]::AppendAllText($logPath, "Failed: $($_.Exception.Message)$([Environment]::NewLine)")
    exit 1
}
