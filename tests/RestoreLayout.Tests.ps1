# Tests which monitors Restore-VddSavedLayout and Restore-VddDisplayDatabase turn on, against simulated displays. Loads the
# module's inline C# with its Win32 imports (SunshineVdd.Native) replaced by a small simulation, so it
# changes no display settings, needs no administrator rights, and also runs in PowerShell 7 on Linux:
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\RestoreLayout.Tests.ps1
$ErrorActionPreference = 'Stop'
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
        public static bool NewMonitorTakesPrimary = false;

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
            if ((flags & 0x20) == 0) return 87;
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
            Current = Pack(paths, modes);
            if ((flags & 0x200) != 0) Database = Current;
            return 0;
        }

        public static int DisplayConfigGetDeviceInfo(byte[] packet)
        {
            if (Get(packet, 0) != 2) return 87;
            string name = Monitors[Get(packet, 16) - 100];
            Encoding.Unicode.GetBytes(name).CopyTo(packet, 36);
            Encoding.Unicode.GetBytes(name).CopyTo(packet, 36 + 128);
            return 0;
        }

        public static int DisplayConfigSetDeviceInfo(byte[] packet) { return 87; }
        public static bool EnumDisplayDevices(string device, uint index, ref DISPLAY_DEVICE d, uint flags) { return false; }
        public static bool EnumDisplaySettingsEx(string device, int mode, ref DEVMODE m, uint flags) { return false; }
        public static int ChangeDisplaySettingsEx(string device, ref DEVMODE m, IntPtr hwnd, uint flags, IntPtr param) { return -1; }
        public static int ChangeDisplaySettingsExNull(IntPtr device, IntPtr m, IntPtr hwnd, uint flags, IntPtr param) { return -1; }
    }
'@

# The module skips its own Add-Type when the types exist already.
$text = [IO.File]::ReadAllText($module) -replace "`r`n", "`n"
$source = [regex]::Match($text, "(?s)Add-Type -TypeDefinition @'\n(.*?)\n'@").Groups[1].Value
$native = [regex]::Match($source, '(?s)    public static class Native\n    \{\n.*?\n    \}').Value
if (-not $native) { throw 'Could not find the Native class in SunshineVdd.psm1' }
Add-Type -TypeDefinition $source.Replace($native, ($fakeNative -replace "`r`n", "`n"))
Import-Module $module -Force -DisableNameChecking

$script:failed = 0
function Assert-Equal($Expected, $Actual, [string]$What) {
    if ($Expected -ceq $Actual) { Write-Host "ok   $What" } else {
        $script:failed++
        Write-Host "FAIL $What`n  expected: $Expected`n  actual:   $Actual" -ForegroundColor Red
    }
}

$acer = 'Acer 0 2560 1440 0 0'
$dell = 'Dell 1 1920 1080 -1920 0'
[SunshineVdd.Native]::Monitors = @('Acer', 'Dell', 'TV', 'MTT1337')
$stateDirectory = Join-Path ([IO.Path]::GetTempPath()) ('vdd-restore-' + [guid]::NewGuid().ToString('N'))

# Saves $Before with $ConnectedBefore as connect does (through the state file), then restores with
# $During on the desktop and $ConnectedAfter connected. Returns the resulting layout.
function Test-Restore {
    param([string[]]$Before, [string[]]$ConnectedBefore, [string[]]$During, [string[]]$ConnectedAfter,
        [string[]]$Remembered, [int]$FailAbovePaths = 99, [switch]$NewMonitorTakesPrimary)
    $sim = [SunshineVdd.Native]
    $sim::FailAbovePaths = $FailAbovePaths
    $sim::NewMonitorTakesPrimary = [bool]$NewMonitorTakesPrimary
    $sim::Connected = [Collections.Generic.List[string]]$ConnectedBefore
    $snapshot = $sim::Layout($Before)
    $sim::Current = $snapshot
    $state = [ordered]@{
        Layout        = (ConvertTo-VddSnapshotRecord $snapshot)
        LayoutTargets = @(Get-VddSnapshotTargets -Snapshot $snapshot)
    }
    Write-VddState -StateDirectory $stateDirectory -State ([pscustomobject]$state)

    $sim::Connected = [Collections.Generic.List[string]]$ConnectedAfter
    $sim::Current = $sim::Layout($During)
    $sim::Database = $null
    if ($Remembered) { $sim::Database = $sim::Layout($Remembered) }
    $ok = Restore-VddSavedLayout -State (Read-VddState -StateDirectory $stateDirectory) -MonitorIdPattern 'MTT1337' -DropVirtual
    if ($ok -ne $true) { return "not restored: $ok" }
    return $sim::Describe($sim::Current)
}

# Applies the layout Windows remembers with $Connected connected. Returns the resulting layout.
function Test-DatabaseRestore {
    param([string[]]$Connected, [string[]]$Remembered, [int]$FailAbovePaths = 99)
    $sim = [SunshineVdd.Native]
    $sim::FailAbovePaths = $FailAbovePaths
    $sim::NewMonitorTakesPrimary = $false
    $sim::Connected = [Collections.Generic.List[string]]$Connected
    $sim::Database = $sim::Layout($Remembered)
    $sim::Current = $sim::Layout(@('MTT1337 2 1280 720 0 0'))
    $ok = Restore-VddDisplayDatabase -MonitorIdPattern 'MTT1337'
    if ($ok -ne $true) { return "not restored: $ok" }
    return $sim::Describe($sim::Current)
}

try {
    $both = 'Acer 2560x1440 (0,0); Dell 1920x1080 (-1920,0)'
    $acerOnly = 'Acer 2560x1440 (0,0)'

    Assert-Equal $both (Test-Restore -Before $acer, $dell -ConnectedBefore Acer, Dell -During 'Acer 0 2560 1440 0 0' -ConnectedAfter Acer, Dell) `
        'both monitors on at connect: both come back'
    Assert-Equal $both (Test-Restore -Before $acer -ConnectedBefore Acer -During 'Dell 0 1920 1080 0 0' -ConnectedAfter Acer, Dell -Remembered $acer, $dell) `
        'a monitor connected mid-stream is on, where Windows remembers it'
    Assert-Equal $both ([SunshineVdd.Native]::Describe([SunshineVdd.Native]::Database)) `
        'Windows remembers the layout with that monitor on'
    Assert-Equal 'Acer 2560x1440 (0,0); Dell 1920x1080 (2560,0)' (Test-Restore -Before $acer -ConnectedBefore Acer -During 'Dell 0 1920 1080 0 0' -ConnectedAfter Acer, Dell -Remembered $acer) `
        'a monitor connected mid-stream is on even if Windows remembers it off'
    Assert-Equal 'Acer 2560x1440 (0,0); Dell 1920x1080 (2560,0)' (Test-Restore -Before $acer -ConnectedBefore Acer -During $acer -ConnectedAfter Acer, Dell -Remembered 'Dell 0 1920 1080 0 0', 'Acer 1 2560 1440 1920 0') `
        'a remembered layout with another primary display is not used'
    Assert-Equal $both (Test-Restore -Before $acer -ConnectedBefore Acer, Dell -During 'Dell 0 1920 1080 0 0' -ConnectedAfter Acer, Dell -Remembered $acer, $dell) `
        'a monitor that was connected but off before the stream is on'
    Assert-Equal "$both; TV 1920x1080 (2560,0)" (Test-Restore -Before $acer, $dell -ConnectedBefore Acer, Dell, TV -During $acer -ConnectedAfter Acer, Dell, TV -Remembered $acer, $dell) `
        'a monitor switched off on purpose is on next to the saved ones, which keep their place'
    [SunshineVdd.Native]::Monitors = @('Acer', 'Dell', 'ATV', 'MTT1337')
    Assert-Equal "ATV 1920x1080 (2560,0); $both" (Test-Restore -Before $acer -ConnectedBefore Acer -During $acer -ConnectedAfter Acer, ATV, Dell -Remembered $acer, $dell) `
        'a monitor Windows does not remember does not displace a remembered one that sorts after it'
    [SunshineVdd.Native]::Monitors = @('Acer', 'Dell', 'TV', 'MTT1337')
    Assert-Equal $acerOnly (Test-Restore -Before $acer -ConnectedBefore Acer -During $acer -ConnectedAfter Acer, MTT1337) `
        'the virtual display is not turned on'
    Assert-Equal $acerOnly (Test-Restore -Before $acer -ConnectedBefore Acer -During $acer -ConnectedAfter Acer, Dell -FailAbovePaths 1) `
        'the saved layout is still restored if the new monitor cannot be added'
    Assert-Equal $acerOnly (Test-Restore -Before $acer -ConnectedBefore Acer -During $acer -ConnectedAfter Acer, Dell -NewMonitorTakesPrimary) `
        'the saved layout is still restored if the new monitor takes over as primary'

    $dellRight = 'Acer 2560x1440 (0,0); Dell 1920x1080 (2560,0)'
    Assert-Equal $both (Test-DatabaseRestore -Connected Acer, Dell -Remembered $acer, $dell) `
        'Windows layout: remembered monitors keep their place'
    Assert-Equal $dellRight (Test-DatabaseRestore -Connected Acer, Dell -Remembered $acer) `
        'Windows layout: a monitor Windows remembers as off is on'
    Assert-Equal $dellRight ([SunshineVdd.Native]::Describe([SunshineVdd.Native]::Database)) `
        'Windows layout: Windows remembers that monitor on afterwards'
    Assert-Equal $acerOnly (Test-DatabaseRestore -Connected Acer, MTT1337 -Remembered $acer) `
        'Windows layout: the virtual display is not turned on'
    Assert-Equal $acerOnly (Test-DatabaseRestore -Connected Acer, Dell -Remembered $acer -FailAbovePaths 1) `
        'Windows layout: still applied if the other monitor cannot be added'
} finally {
    Remove-Item -LiteralPath $stateDirectory -Recurse -Force -ErrorAction SilentlyContinue
}
if ($script:failed) { Write-Host "$($script:failed) failed"; exit 1 }
Write-Host 'All passed'
