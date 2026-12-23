# Simulated displays for the tests: loads the inline C# of scripts\SunshineVdd.psm1 with its Win32
# imports (SunshineVdd.Native) replaced by a small simulation, so that the module changes no display
# settings, needs no administrator rights, and also runs in PowerShell 7 on Linux. Dot-source this file
# in a new PowerShell process, before importing the module. It sets $module to the module's path.
$module = Join-Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts') 'SunshineVdd.psm1'
if ('SunshineVdd.Gdi' -as [type]) { throw 'The SunshineVdd types are already loaded; run this test in a new PowerShell process' }

$fakeNative = @'
    public static class Native
    {
        // Target i has ID 100 + i. All targets are on adapter 7, which has sources 0 to 2.
        public static string[] Monitors = new string[0];
        public static List<string> Connected = new List<string>();
        public static DisplayConfigSnapshot Current;
        public static DisplayConfigSnapshot Database;
        public static int FailAbovePaths = 99;
        // How many of the next supplied layouts are refused.
        public static int RefuseLayouts = 0;
        public static bool NewMonitorTakesPrimary = false;
        // Optional, by monitor name: its device path (default: the name), the modes it offers
        // ("WxH@Hz") and its current refresh rate (default: 60).
        public static Dictionary<string, string> DevicePaths = new Dictionary<string, string>();
        public static Dictionary<string, string[]> Modes = new Dictionary<string, string[]>();
        public static Dictionary<string, int> Rates = new Dictionary<string, int>();
        // Modes that are offered but that the driver rejects.
        public static List<string> RejectedModes = new List<string>();
        // Scale steps above the recommended 100%, by source.
        public static Dictionary<int, int> Scales = new Dictionary<int, int>();

        static void Put(byte[] b, int offset, int value) { BitConverter.GetBytes(value).CopyTo(b, offset); }
        static int Get(byte[] b, int offset) { return BitConverter.ToInt32(b, offset); }

        static byte[] NewPath(int source, int target)
        {
            byte[] p = new byte[72];
            Put(p, 0, 7); Put(p, 8, source); Put(p, 12, -1);
            Put(p, 20, 7); Put(p, 28, 100 + target); Put(p, 32, -1);
            Put(p, 60, Connected.Contains(Monitors[target]) ? 1 : 0);
            return p;
        }

        static byte[] NewSourceMode(int source, int width, int height, int x, int y)
        {
            byte[] m = new byte[64];
            Put(m, 0, 1); Put(m, 4, source); Put(m, 8, 7);
            Put(m, 16, width); Put(m, 20, height); Put(m, 28, x); Put(m, 32, y);
            return m;
        }

        static DisplayConfigSnapshot Pack(List<byte[]> paths, List<byte[]> modes)
        {
            DisplayConfigSnapshot s = new DisplayConfigSnapshot();
            s.PathCount = (uint)paths.Count; s.ModeCount = (uint)modes.Count;
            s.Paths = new byte[paths.Count * 72]; s.Modes = new byte[modes.Count * 64];
            for (int i = 0; i < paths.Count; i++) paths[i].CopyTo(s.Paths, i * 72);
            for (int i = 0; i < modes.Count; i++) modes[i].CopyTo(s.Modes, i * 64);
            return s;
        }

        // Each entry: "monitor source width height x y".
        public static DisplayConfigSnapshot Layout(string[] entries)
        {
            List<byte[]> paths = new List<byte[]>();
            List<byte[]> modes = new List<byte[]>();
            foreach (string entry in entries)
            {
                string[] f = entry.Split(' ');
                byte[] p = NewPath(int.Parse(f[1]), Array.IndexOf(Monitors, f[0]));
                Put(p, 12, modes.Count); Put(p, 68, 1);
                paths.Add(p);
                modes.Add(NewSourceMode(int.Parse(f[1]), int.Parse(f[2]), int.Parse(f[3]), int.Parse(f[4]), int.Parse(f[5])));
            }
            return Pack(paths, modes);
        }

        public static string Describe(DisplayConfigSnapshot s)
        {
            List<string> parts = new List<string>();
            for (int i = 0; i < (int)s.PathCount; i++)
            {
                int m = Get(s.Paths, i * 72 + 12) * 64;
                parts.Add(Monitors[Get(s.Paths, i * 72 + 28) - 100] + " " + Get(s.Modes, m + 16) + "x" + Get(s.Modes, m + 20) +
                    " (" + Get(s.Modes, m + 28) + "," + Get(s.Modes, m + 32) + ")");
            }
            parts.Sort(StringComparer.Ordinal);
            return String.Join("; ", parts.ToArray());
        }

        static DisplayConfigSnapshot Select(uint flags)
        {
            if (flags == 2) return Current;
            if (flags == 4) return Database;
            List<byte[]> paths = new List<byte[]>();
            for (int i = 0; i < (int)Current.PathCount; i++)
            {
                byte[] p = new byte[72];
                Array.Copy(Current.Paths, i * 72, p, 0, 72);
                paths.Add(p);
            }
            for (int t = 0; t < Monitors.Length; t++)
                for (int source = 0; source < 3; source++) paths.Add(NewPath(source, t));
            DisplayConfigSnapshot all = Pack(paths, new List<byte[]>());
            all.ModeCount = Current.ModeCount; all.Modes = Current.Modes;
            return all;
        }

        public static int GetDisplayConfigBufferSizes(uint flags, out uint paths, out uint modes)
        {
            DisplayConfigSnapshot s = Select(flags);
            paths = s == null ? 0 : s.PathCount; modes = s == null ? 0 : s.ModeCount;
            return s == null ? 1610 : 0;
        }

        public static int QueryDisplayConfig(uint flags, ref uint np, byte[] paths, ref uint nm, byte[] modes, IntPtr topology)
        {
            DisplayConfigSnapshot s = Select(flags);
            s.Paths.CopyTo(paths, 0); s.Modes.CopyTo(modes, 0);
            return 0;
        }

        public static int QueryDisplayConfigTopology(uint flags, ref uint np, byte[] paths, ref uint nm, byte[] modes, out uint topology)
        {
            topology = 4;
            return QueryDisplayConfig(flags, ref np, paths, ref nm, modes, IntPtr.Zero);
        }

        // Turns every connected monitor on, side by side, as SDC_TOPOLOGY_EXTEND does.
        public static void Extend()
        {
            List<string> entries = new List<string>();
            for (int i = 0; i < Connected.Count; i++) entries.Add(Connected[i] + " " + i + " 1920 1080 " + i * 1920 + " 0");
            Current = Layout(entries.ToArray());
        }

        // As documented for SetDisplayConfig: exactly the supplied active paths are on afterwards, supplied
        // modes are kept, and a path without a source mode gets one (here: 1920x1080 on the right).
        // SDC_APPLY | SDC_USE_DATABASE_CURRENT (0x8F) applies the remembered layout.
        public static int SetDisplayConfig(uint np, byte[] pathArray, uint nm, byte[] modeArray, uint flags)
        {
            if (flags == 0x8F)
            {
                if (Database == null) return 1610;
                Current = Database;
                return 0;
            }
            if (flags == 0x84) { Extend(); return 0; }
            if (flags == 0x4F) return 0;
            if ((flags & 0x20) == 0) return 87;
            if (RefuseLayouts > 0) { RefuseLayouts--; return 1610; }
            List<byte[]> paths = new List<byte[]>();
            List<byte[]> modes = new List<byte[]>();
            List<int> sources = new List<int>();
            int right = 0;
            for (int pass = 0; pass < 2; pass++)
            {
                for (int i = 0; i < (int)np; i++)
                {
                    byte[] p = new byte[72];
                    Array.Copy(pathArray, i * 72, p, 0, 72);
                    int idx = Get(p, 12);
                    if ((Get(p, 68) & 1) == 0 || (idx == -1) != (pass == 1)) continue;
                    if (!Connected.Contains(Monitors[Get(p, 28) - 100])) return 87;
                    if (sources.Contains(Get(p, 8))) return 87;
                    sources.Add(Get(p, 8));
                    byte[] m = NewSourceMode(Get(p, 8), 1920, 1080, right, 0);
                    if (idx != -1)
                    {
                        if (idx >= nm) return 87;
                        Array.Copy(modeArray, idx * 64, m, 0, 64);
                        if (Get(m, 0) != 1 || Get(m, 4) != Get(p, 8)) return 87;
                    }
                    else if (NewMonitorTakesPrimary)
                    {
                        Put(modes[0], 28, 1920); Put(m, 28, 0);
                    }
                    right = Math.Max(right, Get(m, 28) + Get(m, 16));
                    Put(p, 12, modes.Count); Put(p, 32, -1);
                    paths.Add(p); modes.Add(m);
                }
            }
            if (paths.Count > FailAbovePaths) return 1610;
            bool primary = false;
            foreach (byte[] m in modes) if (Get(m, 28) == 0 && Get(m, 32) == 0) primary = true;
            if (!primary) return 87;
            Current = Pack(paths, modes);
            if ((flags & 0x200) != 0) Database = Current;
            return 0;
        }

        static string DevicePath(string monitor) { return DevicePaths.ContainsKey(monitor) ? DevicePaths[monitor] : monitor; }

        public static int DisplayConfigGetDeviceInfo(byte[] packet)
        {
            int type = Get(packet, 0);
            int id = Get(packet, 16);
            if (type == 1)
            {
                Encoding.Unicode.GetBytes(SourceName(id)).CopyTo(packet, 20);
                return 0;
            }
            if (type == -3)
            {
                Put(packet, 20, 0); Put(packet, 24, Scales.ContainsKey(id) ? Scales[id] : 0); Put(packet, 28, 4);
                return 0;
            }
            if (type != 2) return 87;
            Encoding.Unicode.GetBytes(Monitors[id - 100]).CopyTo(packet, 36);
            Encoding.Unicode.GetBytes(DevicePath(Monitors[id - 100])).CopyTo(packet, 36 + 128);
            return 0;
        }

        public static int DisplayConfigSetDeviceInfo(byte[] packet)
        {
            if (Get(packet, 0) != -4) return 87;
            Scales[Get(packet, 16)] = Get(packet, 20);
            return 0;
        }

        static string SourceName(int source) { return "\\\\.\\DISPLAY" + (source + 1); }

        // The monitors that show the display `device`, and the offset of its source mode in Current.Modes.
        static List<string> MonitorsOn(string device, out int mode)
        {
            List<string> found = new List<string>();
            mode = -1;
            for (int p = 0; p < (int)Current.PathCount * 72; p += 72)
            {
                if (SourceName(Get(Current.Paths, p + 8)) != device) continue;
                found.Add(Monitors[Get(Current.Paths, p + 28) - 100]);
                mode = Get(Current.Paths, p + 12) * 64;
            }
            return found;
        }

        static int Rate(string monitor) { return Rates.ContainsKey(monitor) ? Rates[monitor] : 60; }

        public static bool EnumDisplayDevices(string device, uint index, ref DISPLAY_DEVICE d, uint flags)
        {
            int mode;
            if (device == null)
            {
                if (index >= 3) return false;
                d.DeviceName = SourceName((int)index);
                d.DeviceString = "Simulated GPU";
                d.StateFlags = 0;
                if (MonitorsOn(d.DeviceName, out mode).Count > 0)
                    d.StateFlags = Get(Current.Modes, mode + 28) == 0 && Get(Current.Modes, mode + 32) == 0 ? 5 : 1;
                return true;
            }
            List<string> on = MonitorsOn(device, out mode);
            if (index >= on.Count) return false;
            d.DeviceID = DevicePath(on[(int)index]);
            d.DeviceString = "Generic PnP Monitor";
            return true;
        }

        public static bool EnumDisplaySettingsEx(string device, int number, ref DEVMODE m, uint flags)
        {
            int mode;
            List<string> on = MonitorsOn(device, out mode);
            if (on.Count == 0) return false;
            if (number == -1)
            {
                m.dmPelsWidth = (uint)Get(Current.Modes, mode + 16); m.dmPelsHeight = (uint)Get(Current.Modes, mode + 20);
                m.dmPositionX = Get(Current.Modes, mode + 28); m.dmPositionY = Get(Current.Modes, mode + 32);
                m.dmDisplayFrequency = (uint)Rate(on[0]);
                return true;
            }
            if (!Modes.ContainsKey(on[0]) || number >= Modes[on[0]].Length) return false;
            string[] f = Modes[on[0]][number].Split('x', '@');
            m.dmPelsWidth = uint.Parse(f[0]); m.dmPelsHeight = uint.Parse(f[1]); m.dmDisplayFrequency = uint.Parse(f[2]);
            return true;
        }

        public static int ChangeDisplaySettingsEx(string device, ref DEVMODE m, IntPtr hwnd, uint flags, IntPtr param)
        {
            int mode;
            List<string> on = MonitorsOn(device, out mode);
            string wanted = m.dmPelsWidth + "x" + m.dmPelsHeight + "@" + m.dmDisplayFrequency;
            if (on.Count == 0 || !Modes.ContainsKey(on[0])) return -5;
            if (Array.IndexOf(Modes[on[0]], wanted) < 0 || RejectedModes.Contains(wanted)) return -2;
            if (flags == 2) return 0;
            // A copy, because Database can be the same object: this change is not remembered.
            Current = Pack(Split(Current.Paths, 72), Split(Current.Modes, 64));
            Put(Current.Modes, mode + 16, (int)m.dmPelsWidth); Put(Current.Modes, mode + 20, (int)m.dmPelsHeight);
            Rates[on[0]] = (int)m.dmDisplayFrequency;
            return 0;
        }

        static List<byte[]> Split(byte[] all, int size)
        {
            List<byte[]> parts = new List<byte[]>();
            for (int i = 0; i < all.Length; i += size)
            {
                byte[] part = new byte[size];
                Array.Copy(all, i, part, 0, size);
                parts.Add(part);
            }
            return parts;
        }

        public static int ChangeDisplaySettingsExNull(IntPtr device, IntPtr m, IntPtr hwnd, uint flags, IntPtr param) { return -1; }
    }
'@

# The module skips its own Add-Type when the types exist already.
$text = [IO.File]::ReadAllText($module) -replace "`r`n", "`n"
$source = [regex]::Match($text, "(?s)Add-Type -TypeDefinition @'\n(.*?)\n'@").Groups[1].Value
$native = [regex]::Match($source, '(?s)    public static class Native\n    \{\n.*?\n    \}').Value
if (-not $native) { throw 'Could not find the Native class in SunshineVdd.psm1' }
Add-Type -TypeDefinition $source.Replace($native, ($fakeNative -replace "`r`n", "`n"))
