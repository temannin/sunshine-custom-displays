# SunshineVdd.psm1
# Shared helpers for Connect-VirtualDisplay.ps1, Disconnect-VirtualDisplay.ps1 and Set-StreamDisplay.ps1.
#
# Uses only built-in Windows APIs:
#   - user32 EnumDisplayDevices / EnumDisplaySettingsEx / ChangeDisplaySettingsEx (mode, primary)
#   - user32 QueryDisplayConfig / SetDisplayConfig / DisplayConfigGetDeviceInfo (save/restore topology)
#   - PnpDevice module (Get/Enable/Disable-PnpDevice) for the Virtual Display Driver device
#
# Compatible with Windows PowerShell 5.1 and PowerShell 7+.

Set-StrictMode -Version 2.0

$script:LogPath = $null

if (-not ('SunshineVdd.Gdi' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

namespace SunshineVdd
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct DISPLAY_DEVICE
    {
        public int cb;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string DeviceName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceString;
        public int StateFlags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceID;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceKey;
    }

    // Display variant of DEVMODEW (220 bytes).
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct DEVMODE
    {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
        public ushort dmSpecVersion;
        public ushort dmDriverVersion;
        public ushort dmSize;
        public ushort dmDriverExtra;
        public uint dmFields;
        public int dmPositionX;
        public int dmPositionY;
        public uint dmDisplayOrientation;
        public uint dmDisplayFixedOutput;
        public short dmColor;
        public short dmDuplex;
        public short dmYResolution;
        public short dmTTOption;
        public short dmCollate;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
        public ushort dmLogPixels;
        public uint dmBitsPerPel;
        public uint dmPelsWidth;
        public uint dmPelsHeight;
        public uint dmDisplayFlags;
        public uint dmDisplayFrequency;
        public uint dmICMMethod;
        public uint dmICMIntent;
        public uint dmMediaType;
        public uint dmDitherType;
        public uint dmReserved1;
        public uint dmReserved2;
        public uint dmPanningWidth;
        public uint dmPanningHeight;
    }

    public class DisplayInfo
    {
        public string DeviceName;
        public string AdapterString;
        public string AdapterId;
        public string MonitorIds;
        public string MonitorNames;
        public bool Attached;
        public bool Primary;
        public int X;
        public int Y;
        public int Width;
        public int Height;
        public int Frequency;
    }

    public static class Native
    {
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern bool EnumDisplayDevices(string lpDevice, uint iDevNum, ref DISPLAY_DEVICE lpDisplayDevice, uint dwFlags);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern bool EnumDisplaySettingsEx(string lpszDeviceName, int iModeNum, ref DEVMODE lpDevMode, uint dwFlags);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        public static extern int ChangeDisplaySettingsEx(string lpszDeviceName, ref DEVMODE lpDevMode, IntPtr hwnd, uint dwflags, IntPtr lParam);

        // Overload used to apply pending CDS_NORESET changes: ChangeDisplaySettingsEx(NULL, NULL, NULL, 0, NULL).
        [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "ChangeDisplaySettingsExW")]
        public static extern int ChangeDisplaySettingsExNull(IntPtr lpszDeviceName, IntPtr lpDevMode, IntPtr hwnd, uint dwflags, IntPtr lParam);

        [DllImport("user32.dll")]
        public static extern int GetDisplayConfigBufferSizes(uint flags, out uint numPathArrayElements, out uint numModeInfoArrayElements);

        [DllImport("user32.dll")]
        public static extern int QueryDisplayConfig(uint flags, ref uint numPathArrayElements, [Out] byte[] pathArray, ref uint numModeInfoArrayElements, [Out] byte[] modeInfoArray, IntPtr currentTopologyId);

        // Overload for QDC_DATABASE_CURRENT, which requires a topology ID out parameter.
        [DllImport("user32.dll", EntryPoint = "QueryDisplayConfig")]
        public static extern int QueryDisplayConfigTopology(uint flags, ref uint numPathArrayElements, [Out] byte[] pathArray, ref uint numModeInfoArrayElements, [Out] byte[] modeInfoArray, out uint currentTopologyId);

        [DllImport("user32.dll")]
        public static extern int SetDisplayConfig(uint numPathArrayElements, byte[] pathArray, uint numModeInfoArrayElements, byte[] modeInfoArray, uint flags);

        [DllImport("user32.dll")]
        public static extern int DisplayConfigGetDeviceInfo([In, Out] byte[] requestPacket);

        [DllImport("user32.dll")]
        public static extern int DisplayConfigSetDeviceInfo([In] byte[] setPacket);
    }

    public static class Gdi
    {
        public const uint DISPLAY_DEVICE_ATTACHED_TO_DESKTOP = 0x1;
        public const uint DISPLAY_DEVICE_PRIMARY_DEVICE = 0x4;
        public const uint EDD_GET_DEVICE_INTERFACE_NAME = 0x1;
        public const int ENUM_CURRENT_SETTINGS = -1;
        public const uint DM_POSITION = 0x20;
        public const uint DM_BITSPERPEL = 0x40000;
        public const uint DM_PELSWIDTH = 0x80000;
        public const uint DM_PELSHEIGHT = 0x100000;
        public const uint DM_DISPLAYFREQUENCY = 0x400000;
        public const uint CDS_UPDATEREGISTRY = 0x1;
        public const uint CDS_TEST = 0x2;
        public const uint CDS_SET_PRIMARY = 0x10;
        public const uint CDS_NORESET = 0x10000000;

        static DISPLAY_DEVICE NewDisplayDevice()
        {
            DISPLAY_DEVICE d = new DISPLAY_DEVICE();
            d.cb = Marshal.SizeOf(typeof(DISPLAY_DEVICE));
            return d;
        }

        static DEVMODE NewDevMode()
        {
            DEVMODE m = new DEVMODE();
            m.dmSize = (ushort)Marshal.SizeOf(typeof(DEVMODE));
            m.dmDeviceName = "";
            m.dmFormName = "";
            return m;
        }

        public static List<DisplayInfo> GetDisplays()
        {
            List<DisplayInfo> result = new List<DisplayInfo>();
            for (uint i = 0; ; i++)
            {
                DISPLAY_DEVICE adapter = NewDisplayDevice();
                if (!Native.EnumDisplayDevices(null, i, ref adapter, 0)) break;

                DisplayInfo info = new DisplayInfo();
                info.DeviceName = adapter.DeviceName;
                info.AdapterString = adapter.DeviceString;
                info.AdapterId = adapter.DeviceID;
                info.Attached = (((uint)adapter.StateFlags) & DISPLAY_DEVICE_ATTACHED_TO_DESKTOP) != 0;
                info.Primary = (((uint)adapter.StateFlags) & DISPLAY_DEVICE_PRIMARY_DEVICE) != 0;

                List<string> ids = new List<string>();
                List<string> names = new List<string>();
                for (uint j = 0; ; j++)
                {
                    DISPLAY_DEVICE mon = NewDisplayDevice();
                    if (!Native.EnumDisplayDevices(adapter.DeviceName, j, ref mon, EDD_GET_DEVICE_INTERFACE_NAME)) break;
                    ids.Add(mon.DeviceID);
                    names.Add(mon.DeviceString);
                }
                info.MonitorIds = String.Join(";", ids.ToArray());
                info.MonitorNames = String.Join(";", names.ToArray());

                DEVMODE m = NewDevMode();
                if (info.Attached && Native.EnumDisplaySettingsEx(adapter.DeviceName, ENUM_CURRENT_SETTINGS, ref m, 0))
                {
                    info.X = m.dmPositionX;
                    info.Y = m.dmPositionY;
                    info.Width = (int)m.dmPelsWidth;
                    info.Height = (int)m.dmPelsHeight;
                    info.Frequency = (int)m.dmDisplayFrequency;
                }
                result.Add(info);
            }
            return result;
        }

        public static List<string> GetModes(string deviceName)
        {
            List<string> modes = new List<string>();
            for (int i = 0; ; i++)
            {
                DEVMODE m = NewDevMode();
                if (!Native.EnumDisplaySettingsEx(deviceName, i, ref m, 0)) break;
                string s = m.dmPelsWidth + "x" + m.dmPelsHeight + "@" + m.dmDisplayFrequency;
                if (!modes.Contains(s)) modes.Add(s);
            }
            return modes;
        }

        // Returns a DISP_CHANGE_* code (0 = success). frequency <= 0 keeps the driver's choice.
        // The change is dynamic (no CDS_UPDATEREGISTRY): CDS_UPDATEREGISTRY would save the whole
        // current layout, including any monitor that is off at that moment, to the Windows display
        // database, which Windows applies again the next time the virtual display appears.
        public static int SetMode(string deviceName, int width, int height, int frequency, bool testOnly)
        {
            DEVMODE m = NewDevMode();
            if (!Native.EnumDisplaySettingsEx(deviceName, ENUM_CURRENT_SETTINGS, ref m, 0))
            {
                m = NewDevMode();
            }
            m.dmPelsWidth = (uint)width;
            m.dmPelsHeight = (uint)height;
            m.dmFields = DM_PELSWIDTH | DM_PELSHEIGHT;
            if (frequency > 0)
            {
                m.dmDisplayFrequency = (uint)frequency;
                m.dmFields |= DM_DISPLAYFREQUENCY;
            }
            uint flags = testOnly ? CDS_TEST : 0;
            return Native.ChangeDisplaySettingsEx(deviceName, ref m, IntPtr.Zero, flags, IntPtr.Zero);
        }

        // Describes the call that SetPrimary last ran, for logging when it fails.
        public static string LastStep = "";

        // Legacy fallback: makes deviceName the primary display by moving it to (0,0) and shifting
        // every other attached display by the same offset, then applying all changes at once.
        // CDS_NORESET only works with CDS_UPDATEREGISTRY, so this does save the layout to the
        // Windows display database; it only runs when the SetDisplayConfig route fails.
        public static int SetPrimary(string deviceName)
        {
            LastStep = "read current settings of " + deviceName;
            DEVMODE target = NewDevMode();
            if (!Native.EnumDisplaySettingsEx(deviceName, ENUM_CURRENT_SETTINGS, ref target, 0)) return -100;
            int ox = target.dmPositionX;
            int oy = target.dmPositionY;
            int r;

            foreach (DisplayInfo d in GetDisplays())
            {
                if (!d.Attached || String.Equals(d.DeviceName, deviceName, StringComparison.OrdinalIgnoreCase)) continue;
                DEVMODE m = NewDevMode();
                if (!Native.EnumDisplaySettingsEx(d.DeviceName, ENUM_CURRENT_SETTINGS, ref m, 0)) continue;
                m.dmFields = DM_POSITION;
                m.dmPositionX = m.dmPositionX - ox;
                m.dmPositionY = m.dmPositionY - oy;
                LastStep = "move " + d.DeviceName + " to (" + m.dmPositionX + "," + m.dmPositionY + ")";
                r = Native.ChangeDisplaySettingsEx(d.DeviceName, ref m, IntPtr.Zero, CDS_UPDATEREGISTRY | CDS_NORESET, IntPtr.Zero);
                if (r != 0) return r;
            }

            target.dmFields = DM_POSITION;
            target.dmPositionX = 0;
            target.dmPositionY = 0;
            LastStep = "set " + deviceName + " as primary at (0,0)";
            r = Native.ChangeDisplaySettingsEx(deviceName, ref target, IntPtr.Zero, CDS_SET_PRIMARY | CDS_UPDATEREGISTRY | CDS_NORESET, IntPtr.Zero);
            if (r != 0) return r;
            LastStep = "apply pending changes";
            return Native.ChangeDisplaySettingsExNull(IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, 0, IntPtr.Zero);
        }
    }

    // Raw-buffer wrapper over the CCD (Connecting and Configuring Displays) API.
    // DISPLAYCONFIG_PATH_INFO is 72 bytes, DISPLAYCONFIG_MODE_INFO is 64 bytes.
    public class DisplayConfigSnapshot
    {
        public uint PathCount;
        public uint ModeCount;
        public byte[] Paths;
        public byte[] Modes;
    }

    public static class Ccd
    {
        public const int PathSize = 72;
        public const int ModeSize = 64;
        public const uint QDC_ALL_PATHS = 0x1;
        public const uint QDC_ONLY_ACTIVE_PATHS = 0x2;
        public const uint QDC_DATABASE_CURRENT = 0x4;
        public const uint SDC_TOPOLOGY_EXTEND = 0x4;
        public const uint SDC_USE_DATABASE_CURRENT = 0xF;
        public const uint SDC_USE_SUPPLIED_DISPLAY_CONFIG = 0x20;
        public const uint SDC_VALIDATE = 0x40;
        public const uint SDC_APPLY = 0x80;
        public const uint SDC_SAVE_TO_DATABASE = 0x200;
        public const uint SDC_ALLOW_CHANGES = 0x400;
        public const uint DISPLAYCONFIG_PATH_ACTIVE = 0x1;
        public const uint MODE_IDX_INVALID = 0xFFFFFFFF;
        const int ERROR_INSUFFICIENT_BUFFER = 122;

        public static DisplayConfigSnapshot Query(bool activeOnly)
        {
            uint flags = activeOnly ? QDC_ONLY_ACTIVE_PATHS : QDC_ALL_PATHS;
            for (int attempt = 0; attempt < 5; attempt++)
            {
                uint np, nm;
                int r = Native.GetDisplayConfigBufferSizes(flags, out np, out nm);
                if (r != 0) throw new System.ComponentModel.Win32Exception(r, "GetDisplayConfigBufferSizes failed");
                byte[] paths = new byte[np * PathSize];
                byte[] modes = new byte[nm * ModeSize];
                r = Native.QueryDisplayConfig(flags, ref np, paths, ref nm, modes, IntPtr.Zero);
                if (r == ERROR_INSUFFICIENT_BUFFER) continue;
                if (r != 0) throw new System.ComponentModel.Win32Exception(r, "QueryDisplayConfig failed");
                DisplayConfigSnapshot s = new DisplayConfigSnapshot();
                s.PathCount = np;
                s.ModeCount = nm;
                s.Paths = new byte[np * PathSize];
                s.Modes = new byte[nm * ModeSize];
                Array.Copy(paths, s.Paths, s.Paths.Length);
                Array.Copy(modes, s.Modes, s.Modes.Length);
                return s;
            }
            throw new InvalidOperationException("QueryDisplayConfig kept reporting an insufficient buffer");
        }

        // The layout the Windows display database holds for the monitors connected now, i.e. what
        // Windows applies when this set of monitors appears. topologyId is a DISPLAYCONFIG_TOPOLOGY_ID
        // (1 internal, 2 clone, 4 extend, 8 external).
        public static DisplayConfigSnapshot QueryDatabase(out uint topologyId)
        {
            topologyId = 0;
            for (int attempt = 0; attempt < 5; attempt++)
            {
                uint np, nm;
                int r = Native.GetDisplayConfigBufferSizes(QDC_DATABASE_CURRENT, out np, out nm);
                if (r != 0) throw new System.ComponentModel.Win32Exception(r, "GetDisplayConfigBufferSizes(QDC_DATABASE_CURRENT) failed");
                byte[] paths = new byte[np * PathSize];
                byte[] modes = new byte[nm * ModeSize];
                r = Native.QueryDisplayConfigTopology(QDC_DATABASE_CURRENT, ref np, paths, ref nm, modes, out topologyId);
                if (r == ERROR_INSUFFICIENT_BUFFER) continue;
                if (r != 0) throw new System.ComponentModel.Win32Exception(r, "QueryDisplayConfig(QDC_DATABASE_CURRENT) failed");
                DisplayConfigSnapshot s = new DisplayConfigSnapshot();
                s.PathCount = np;
                s.ModeCount = nm;
                s.Paths = new byte[np * PathSize];
                s.Modes = new byte[nm * ModeSize];
                Array.Copy(paths, s.Paths, s.Paths.Length);
                Array.Copy(modes, s.Modes, s.Modes.Length);
                return s;
            }
            throw new InvalidOperationException("QueryDisplayConfig(QDC_DATABASE_CURRENT) kept reporting an insufficient buffer");
        }

        // Returns a Win32 error code (0 = success).
        public static int Apply(DisplayConfigSnapshot s, uint flags)
        {
            return Native.SetDisplayConfig(s.PathCount, s.Paths, s.ModeCount, s.Modes, flags);
        }

        // Applies a topology/database flag without supplying paths (e.g. SDC_TOPOLOGY_EXTEND | SDC_APPLY).
        public static int ApplyTopology(uint flags)
        {
            return Native.SetDisplayConfig(0, null, 0, null, flags);
        }

        static string ReadWString(byte[] buf, int offset, int maxChars)
        {
            string s = Encoding.Unicode.GetString(buf, offset, maxChars * 2);
            int nul = s.IndexOf('\0');
            return nul >= 0 ? s.Substring(0, nul) : s;
        }

        static void WriteHeader(byte[] packet, uint type, byte[] paths, int luidOffset, int idOffset)
        {
            BitConverter.GetBytes(type).CopyTo(packet, 0);
            BitConverter.GetBytes((uint)packet.Length).CopyTo(packet, 4);
            Array.Copy(paths, luidOffset, packet, 8, 8);
            Array.Copy(paths, idOffset, packet, 16, 4);
        }

        // DISPLAYCONFIG_SOURCE_DEVICE_NAME: header(20) + viewGdiDeviceName[32] = 84 bytes.
        public static string GetSourceGdiName(DisplayConfigSnapshot s, int pathIndex)
        {
            int p = pathIndex * PathSize;
            byte[] packet = new byte[84];
            WriteHeader(packet, 1, s.Paths, p + 0, p + 8);
            if (Native.DisplayConfigGetDeviceInfo(packet) != 0) return "";
            return ReadWString(packet, 20, 32);
        }

        // DISPLAYCONFIG_TARGET_DEVICE_NAME: header(20) + flags(4) + tech(4) + ids(4) + connector(4)
        //   + monitorFriendlyDeviceName[64] + monitorDevicePath[128] = 420 bytes.
        public static string GetTargetDevicePath(DisplayConfigSnapshot s, int pathIndex)
        {
            byte[] packet = GetTargetPacket(s, pathIndex);
            return packet == null ? "" : ReadWString(packet, 36 + 128, 128);
        }

        public static string GetTargetFriendlyName(DisplayConfigSnapshot s, int pathIndex)
        {
            byte[] packet = GetTargetPacket(s, pathIndex);
            return packet == null ? "" : ReadWString(packet, 36, 64);
        }

        static byte[] GetTargetPacket(DisplayConfigSnapshot s, int pathIndex)
        {
            int p = pathIndex * PathSize;
            byte[] packet = new byte[420];
            WriteHeader(packet, 2, s.Paths, p + 20, p + 28);
            if (Native.DisplayConfigGetDeviceInfo(packet) != 0) return null;
            return packet;
        }

        // Adapter LUID (LowPart + HighPart as one little-endian 64-bit value) and ID of a path's target.
        public static long GetTargetAdapterLuid(DisplayConfigSnapshot s, int pathIndex)
        {
            return BitConverter.ToInt64(s.Paths, pathIndex * PathSize + 20);
        }

        public static uint GetTargetId(DisplayConfigSnapshot s, int pathIndex)
        {
            return BitConverter.ToUInt32(s.Paths, pathIndex * PathSize + 28);
        }

        // targetInfo.targetAvailable: a monitor is connected to the target.
        public static bool IsTargetAvailable(DisplayConfigSnapshot s, int pathIndex)
        {
            return BitConverter.ToInt32(s.Paths, pathIndex * PathSize + 60) != 0;
        }

        // Builds a snapshot from the paths at `indices`, moving path k's target to adapter
        // newLuids[k] and target newTargetIds[k]. The path's source and its mode entries move with
        // it when they were on the target's old adapter. Mode entries are copied once each and
        // re-indexed; entries used only by left-out paths are dropped, so the result never refers
        // to an adapter that no longer exists.
        public static DisplayConfigSnapshot Remap(DisplayConfigSnapshot s, int[] indices, long[] newLuids, uint[] newTargetIds)
        {
            List<byte[]> paths = new List<byte[]>();
            List<byte[]> modes = new List<byte[]>();
            Dictionary<uint, int> modeMap = new Dictionary<uint, int>();
            for (int k = 0; k < indices.Length; k++)
            {
                byte[] path = new byte[PathSize];
                Array.Copy(s.Paths, indices[k] * PathSize, path, 0, PathSize);
                long oldLuid = BitConverter.ToInt64(path, 20);
                if (BitConverter.ToInt64(path, 0) == oldLuid) BitConverter.GetBytes(newLuids[k]).CopyTo(path, 0);
                BitConverter.GetBytes(newLuids[k]).CopyTo(path, 20);
                BitConverter.GetBytes(newTargetIds[k]).CopyTo(path, 28);
                RemapMode(s, path, 12, oldLuid, newLuids[k], false, 0, modes, modeMap);
                RemapMode(s, path, 32, oldLuid, newLuids[k], true, newTargetIds[k], modes, modeMap);
                paths.Add(path);
            }
            DisplayConfigSnapshot r = new DisplayConfigSnapshot();
            r.PathCount = (uint)paths.Count;
            r.ModeCount = (uint)modes.Count;
            r.Paths = new byte[paths.Count * PathSize];
            r.Modes = new byte[modes.Count * ModeSize];
            for (int i = 0; i < paths.Count; i++) Array.Copy(paths[i], 0, r.Paths, i * PathSize, PathSize);
            for (int i = 0; i < modes.Count; i++) Array.Copy(modes[i], 0, r.Modes, i * ModeSize, ModeSize);
            return r;
        }

        // Appends b's paths and mode entries to a's, re-indexing b's mode references. The two must
        // not share a source (adapter + source ID), e.g. physical paths and the virtual display's.
        public static DisplayConfigSnapshot Combine(DisplayConfigSnapshot a, DisplayConfigSnapshot b)
        {
            DisplayConfigSnapshot r = new DisplayConfigSnapshot();
            r.PathCount = a.PathCount + b.PathCount;
            r.ModeCount = a.ModeCount + b.ModeCount;
            r.Paths = new byte[r.PathCount * PathSize];
            r.Modes = new byte[r.ModeCount * ModeSize];
            Array.Copy(a.Paths, 0, r.Paths, 0, (int)a.PathCount * PathSize);
            Array.Copy(b.Paths, 0, r.Paths, (int)a.PathCount * PathSize, (int)b.PathCount * PathSize);
            Array.Copy(a.Modes, 0, r.Modes, 0, (int)a.ModeCount * ModeSize);
            Array.Copy(b.Modes, 0, r.Modes, (int)a.ModeCount * ModeSize, (int)b.ModeCount * ModeSize);
            for (int i = (int)a.PathCount; i < (int)r.PathCount; i++)
            {
                foreach (int offset in new int[] { 12, 32 })
                {
                    int p = i * PathSize + offset;
                    uint idx = BitConverter.ToUInt32(r.Paths, p);
                    if (idx == MODE_IDX_INVALID) continue;
                    BitConverter.GetBytes(idx + a.ModeCount).CopyTo(r.Paths, p);
                }
            }
            return r;
        }

        static void RemapMode(DisplayConfigSnapshot s, byte[] path, int idxOffset, long oldLuid, long newLuid, bool setId, uint newId, List<byte[]> modes, Dictionary<uint, int> modeMap)
        {
            uint idx = BitConverter.ToUInt32(path, idxOffset);
            if (idx == MODE_IDX_INVALID || idx >= s.ModeCount)
            {
                BitConverter.GetBytes(MODE_IDX_INVALID).CopyTo(path, idxOffset);
                return;
            }
            int newIdx;
            if (!modeMap.TryGetValue(idx, out newIdx))
            {
                byte[] m = new byte[ModeSize];
                Array.Copy(s.Modes, (int)idx * ModeSize, m, 0, ModeSize);
                if (BitConverter.ToInt64(m, 8) == oldLuid) BitConverter.GetBytes(newLuid).CopyTo(m, 8);
                if (setId) BitConverter.GetBytes(newId).CopyTo(m, 4);
                newIdx = modes.Count;
                modes.Add(m);
                modeMap[idx] = newIdx;
            }
            BitConverter.GetBytes((uint)newIdx).CopyTo(path, idxOffset);
        }

        public static bool IsPathActive(DisplayConfigSnapshot s, int pathIndex)
        {
            uint flags = BitConverter.ToUInt32(s.Paths, pathIndex * PathSize + 68);
            return (flags & DISPLAYCONFIG_PATH_ACTIVE) != 0;
        }

        public static void DeactivatePath(DisplayConfigSnapshot s, int pathIndex)
        {
            int p = pathIndex * PathSize;
            uint flags = BitConverter.ToUInt32(s.Paths, p + 68) & ~DISPLAYCONFIG_PATH_ACTIVE;
            BitConverter.GetBytes(flags).CopyTo(s.Paths, p + 68);
            BitConverter.GetBytes(MODE_IDX_INVALID).CopyTo(s.Paths, p + 12); // sourceInfo.modeInfoIdx
            BitConverter.GetBytes(MODE_IDX_INVALID).CopyTo(s.Paths, p + 32); // targetInfo.modeInfoIdx
        }

        // Marks a path active without a source or target mode, so SetDisplayConfig picks the modes.
        public static void ActivatePath(DisplayConfigSnapshot s, int pathIndex)
        {
            DeactivatePath(s, pathIndex);
            int p = pathIndex * PathSize + 68;
            BitConverter.GetBytes(BitConverter.ToUInt32(s.Paths, p) | DISPLAYCONFIG_PATH_ACTIVE).CopyTo(s.Paths, p);
        }

        // Whether a path of `layout` already uses the source (adapter + source ID) of path pathIndex in s.
        public static bool IsSourceUsed(DisplayConfigSnapshot layout, DisplayConfigSnapshot s, int pathIndex)
        {
            int p = pathIndex * PathSize;
            for (int q = 0; q < (int)layout.PathCount * PathSize; q += PathSize)
            {
                if (BitConverter.ToInt64(layout.Paths, q) == BitConverter.ToInt64(s.Paths, p) &&
                    BitConverter.ToUInt32(layout.Paths, q + 8) == BitConverter.ToUInt32(s.Paths, p + 8)) return true;
            }
            return false;
        }

        // Reads the desktop position of the source mode referenced by a path.
        public static bool GetSourcePosition(DisplayConfigSnapshot s, int pathIndex, out int x, out int y)
        {
            x = 0;
            y = 0;
            uint idx = BitConverter.ToUInt32(s.Paths, pathIndex * PathSize + 12);
            if (idx == MODE_IDX_INVALID || idx >= s.ModeCount) return false;
            int m = (int)idx * ModeSize;
            if (BitConverter.ToUInt32(s.Modes, m) != 1) return false; // DISPLAYCONFIG_MODE_INFO_TYPE_SOURCE
            x = BitConverter.ToInt32(s.Modes, m + 28);
            y = BitConverter.ToInt32(s.Modes, m + 32);
            return true;
        }

        // Reads the desktop size (width x height) of the source mode referenced by a path.
        public static bool GetSourceSize(DisplayConfigSnapshot s, int pathIndex, out int width, out int height)
        {
            width = 0;
            height = 0;
            uint idx = BitConverter.ToUInt32(s.Paths, pathIndex * PathSize + 12);
            if (idx == MODE_IDX_INVALID || idx >= s.ModeCount) return false;
            int m = (int)idx * ModeSize;
            if (BitConverter.ToUInt32(s.Modes, m) != 1) return false; // DISPLAYCONFIG_MODE_INFO_TYPE_SOURCE
            width = (int)BitConverter.ToUInt32(s.Modes, m + 16);
            height = (int)BitConverter.ToUInt32(s.Modes, m + 20);
            return true;
        }

        // Shifts every source mode (each desktop region) by (dx, dy). Windows treats the source at
        // (0,0) as the primary display, so shifting the whole layout picks the new primary.
        public static void OffsetSourcePositions(DisplayConfigSnapshot s, int dx, int dy)
        {
            for (int i = 0; i < (int)s.ModeCount; i++)
            {
                int m = i * ModeSize;
                if (BitConverter.ToUInt32(s.Modes, m) != 1) continue;
                int x = BitConverter.ToInt32(s.Modes, m + 28);
                int y = BitConverter.ToInt32(s.Modes, m + 32);
                BitConverter.GetBytes(x + dx).CopyTo(s.Modes, m + 28);
                BitConverter.GetBytes(y + dy).CopyTo(s.Modes, m + 32);
            }
        }

        // ---- Per-monitor DPI scaling (undocumented) ----
        // Layout and values follow the open-source SetDPI tool (github.com/imniko/SetDPI, DpiHelper.h):
        //   DISPLAYCONFIG_DEVICE_INFO_GET_DPI_SCALE = -3: header(20) + minScaleRel, curScaleRel, maxScaleRel (int32) = 0x20 bytes
        //   DISPLAYCONFIG_DEVICE_INFO_SET_DPI_SCALE = -4: header(20) + scaleRel (int32) = 0x18 bytes
        // DPI scale is a property of the source. All values are steps relative to the recommended
        // scale, indexed into DpiValues (as observed in the Settings app).
        public static readonly int[] DpiValues = new int[] { 100, 125, 150, 175, 200, 225, 250, 300, 350, 400, 450, 500 };

        // Returns a Win32 error code (0 = success).
        public static int GetDpiScale(DisplayConfigSnapshot s, int pathIndex, out int minRel, out int curRel, out int maxRel)
        {
            int p = pathIndex * PathSize;
            byte[] packet = new byte[0x20];
            WriteHeader(packet, unchecked((uint)-3), s.Paths, p + 0, p + 8);
            int r = Native.DisplayConfigGetDeviceInfo(packet);
            minRel = BitConverter.ToInt32(packet, 20);
            curRel = BitConverter.ToInt32(packet, 24);
            maxRel = BitConverter.ToInt32(packet, 28);
            return r;
        }

        // Returns a Win32 error code (0 = success).
        public static int SetDpiScale(DisplayConfigSnapshot s, int pathIndex, int scaleRel)
        {
            int p = pathIndex * PathSize;
            byte[] packet = new byte[0x18];
            WriteHeader(packet, unchecked((uint)-4), s.Paths, p + 0, p + 8);
            BitConverter.GetBytes(scaleRel).CopyTo(packet, 20);
            return Native.DisplayConfigSetDeviceInfo(packet);
        }

        // Moves the source mode referenced by a path to the given desktop position.
        public static void SetSourcePosition(DisplayConfigSnapshot s, int pathIndex, int x, int y)
        {
            uint idx = BitConverter.ToUInt32(s.Paths, pathIndex * PathSize + 12);
            if (idx == MODE_IDX_INVALID || idx >= s.ModeCount) return;
            int m = (int)idx * ModeSize;
            if (BitConverter.ToUInt32(s.Modes, m) != 1) return; // DISPLAYCONFIG_MODE_INFO_TYPE_SOURCE
            BitConverter.GetBytes(x).CopyTo(s.Modes, m + 28);
            BitConverter.GetBytes(y).CopyTo(s.Modes, m + 32);
        }
    }

    // Names the desktop this process runs on and the desktop that receives input. SetDisplayConfig
    // fails with ERROR_ACCESS_DENIED when the caller cannot reach the input desktop (for example
    // while the lock screen or a UAC prompt is showing).
    public static class Desk
    {
        [DllImport("user32.dll", SetLastError = true)]
        static extern IntPtr OpenInputDesktop(uint dwFlags, bool fInherit, uint dwDesiredAccess);

        [DllImport("user32.dll", SetLastError = true)]
        static extern bool CloseDesktop(IntPtr hDesktop);

        [DllImport("user32.dll", SetLastError = true)]
        static extern IntPtr GetThreadDesktop(uint dwThreadId);

        [DllImport("kernel32.dll")]
        static extern uint GetCurrentThreadId();

        [DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        static extern bool GetUserObjectInformation(IntPtr hObj, int nIndex, StringBuilder pvInfo, int nLength, out int lpnLengthNeeded);

        static string Name(IntPtr h)
        {
            StringBuilder sb = new StringBuilder(256);
            int needed;
            if (GetUserObjectInformation(h, 2, sb, sb.Capacity * 2, out needed)) return sb.ToString(); // UOI_NAME
            return "? (error " + Marshal.GetLastWin32Error() + ")";
        }

        public static string Describe()
        {
            string own = Name(GetThreadDesktop(GetCurrentThreadId()));
            IntPtr h = OpenInputDesktop(0, false, 0x0001); // DESKTOP_READOBJECTS
            string input;
            if (h == IntPtr.Zero)
            {
                input = "not accessible (error " + Marshal.GetLastWin32Error() + ")";
            }
            else
            {
                input = Name(h);
                CloseDesktop(h);
            }
            return "own desktop=" + own + ", input desktop=" + input;
        }
    }
}
'@
}

# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------

function Initialize-VddLog {
    param([Parameter(Mandatory)][string]$Path)
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    # Simple rotation: keep one previous log once the current one passes 1 MB.
    if ((Test-Path -LiteralPath $Path) -and ((Get-Item -LiteralPath $Path).Length -gt 1MB)) {
        Move-Item -LiteralPath $Path -Destination "$Path.1" -Force
    }
    $script:LogPath = $Path
}

function Write-VddLog {
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Message,
        [ValidateSet('INFO', 'WARN', 'ERROR', 'DEBUG')][string]$Level = 'INFO'
    )
    $line = '{0} [{1}] [pid {2}] {3}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'), $Level, $PID, $Message
    if ($script:LogPath) {
        try { Add-Content -LiteralPath $script:LogPath -Value $line -Encoding UTF8 } catch { }
    }
    Write-Host $line
}

function Test-VddAdmin {
    $principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# ---------------------------------------------------------------------------
# Virtual Display Driver configuration (vdd_settings.xml)
# ---------------------------------------------------------------------------

function Resolve-VddSettingsPath {
    param([string]$Override)
    if ($Override) { return $Override }
    # The driver reads HKLM\SOFTWARE\MikeTheTech\VirtualDisplayDriver\VDDPATH (a folder) and
    # falls back to C:\VirtualDisplayDriver when that value is absent.
    $folder = 'C:\VirtualDisplayDriver'
    try {
        $value = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\MikeTheTech\VirtualDisplayDriver' -Name 'VDDPATH' -ErrorAction Stop
        if ($value.VDDPATH) { $folder = $value.VDDPATH }
    } catch { }
    return (Join-Path $folder 'vdd_settings.xml')
}

function Save-VddXml {
    param([xml]$Document, [string]$Path)
    $settings = New-Object System.Xml.XmlWriterSettings
    $settings.Indent = $true
    $settings.IndentChars = '    '
    $settings.Encoding = New-Object System.Text.UTF8Encoding($false)
    $tmp = "$Path.tmp"
    $writer = [System.Xml.XmlWriter]::Create($tmp, $settings)
    try { $Document.Save($writer) } finally { $writer.Close() }
    Move-Item -LiteralPath $tmp -Destination $Path -Force
}

# Ensures vdd_settings.xml offers WIDTHxHEIGHT@REFRESH. Returns $true when the file was changed
# (the driver only reads the file when it starts, so a change requires a device restart).
function Set-VddModeAvailable {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][int]$Width,
        [Parameter(Mandatory)][int]$Height,
        [Parameter(Mandatory)][double]$RefreshRate
    )
    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Virtual Display Driver settings file not found: $Path (pass -VddSettingsPath if it lives elsewhere)"
    }
    $doc = New-Object System.Xml.XmlDocument
    $doc.PreserveWhitespace = $false
    $doc.Load($Path)
    $root = $doc.SelectSingleNode('/vdd_settings')
    if ($null -eq $root) { throw "Unexpected format in ${Path}: no <vdd_settings> root element" }

    $globalRates = @()
    foreach ($node in $root.SelectNodes('global/g_refresh_rate')) {
        $v = 0.0
        if ([double]::TryParse($node.InnerText.Trim(), [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$v)) { $globalRates += $v }
    }

    $resolutions = $root.SelectSingleNode('resolutions')
    $sizeListed = $false
    if ($null -ne $resolutions) {
        foreach ($res in $resolutions.SelectNodes('resolution')) {
            $w = $res.SelectSingleNode('width'); $h = $res.SelectSingleNode('height'); $r = $res.SelectSingleNode('refresh_rate')
            if ($null -eq $w -or $null -eq $h) { continue }
            if ([int]$w.InnerText.Trim() -ne $Width -or [int]$h.InnerText.Trim() -ne $Height) { continue }
            $sizeListed = $true
            if ($null -ne $r) {
                $rate = [double]::Parse($r.InnerText.Trim(), [Globalization.CultureInfo]::InvariantCulture)
                if ([math]::Abs($rate - $RefreshRate) -lt 0.01) {
                    Write-VddLog "Mode ${Width}x${Height}@${RefreshRate} already listed in $Path"
                    return $false
                }
            }
        }
    }
    # The driver combines every <g_refresh_rate> with every listed resolution (integer rates only).
    if ($sizeListed) {
        foreach ($g in $globalRates) {
            if ([math]::Abs($g - $RefreshRate) -lt 0.01) {
                Write-VddLog "Mode ${Width}x${Height} listed and ${RefreshRate} Hz is a global refresh rate in $Path"
                return $false
            }
        }
    }

    $backup = "$Path.sunshine-backup"
    if (-not (Test-Path -LiteralPath $backup)) {
        Copy-Item -LiteralPath $Path -Destination $backup
        Write-VddLog "Backed up original driver settings to $backup"
    }
    if ($null -eq $resolutions) {
        $resolutions = $doc.CreateElement('resolutions')
        [void]$root.AppendChild($resolutions)
    }
    $entry = $doc.CreateElement('resolution')
    foreach ($pair in @(@('width', "$Width"), @('height', "$Height"), @('refresh_rate', $RefreshRate.ToString([Globalization.CultureInfo]::InvariantCulture)))) {
        $el = $doc.CreateElement($pair[0])
        $el.InnerText = $pair[1]
        [void]$entry.AppendChild($el)
    }
    [void]$resolutions.AppendChild($entry)
    Save-VddXml -Document $doc -Path $Path
    Write-VddLog "Added mode ${Width}x${Height}@${RefreshRate} to $Path"
    return $true
}

# ---------------------------------------------------------------------------
# PnP device (the driver's adapter)
# ---------------------------------------------------------------------------

function Get-VddDevice {
    param([string[]]$HardwareIds, [string[]]$FriendlyNames)
    $all = @(Get-PnpDevice -Class Display -ErrorAction SilentlyContinue)
    $found = @($all | Where-Object {
            $dev = $_
            $byHwid = $false
            foreach ($id in $HardwareIds) { if (@($dev.HardwareID) -contains $id) { $byHwid = $true } }
            $byHwid -or ($FriendlyNames -contains $dev.FriendlyName)
        })
    if ($found.Count -eq 0) {
        throw ("Virtual Display Driver device not found (hardware IDs: {0}; names: {1}). Display-class devices present: {2}" -f
            ($HardwareIds -join ', '), ($FriendlyNames -join ', '), (($all | ForEach-Object { "$($_.FriendlyName) [$($_.InstanceId)]" }) -join '; '))
    }
    if ($found.Count -gt 1) {
        Write-VddLog ("Multiple matching devices found, using the first: {0}" -f (($found | ForEach-Object { $_.InstanceId }) -join ', ')) 'WARN'
    }
    return $found[0]
}

function Test-VddDeviceEnabled {
    param([Parameter(Mandatory)][string]$InstanceId)
    $dev = Get-PnpDevice -InstanceId $InstanceId -ErrorAction Stop
    return ($dev.Status -eq 'OK')
}

# Describes a device's PnP state for the log, e.g. "status=Error problem=22" (22 = disabled,
# 14 = needs a restart).
function Get-VddDeviceStatusText {
    param([Parameter(Mandatory)][string]$InstanceId)
    $dev = Get-PnpDevice -InstanceId $InstanceId -ErrorAction Stop
    $text = "status=$($dev.Status)"
    if ($dev.PSObject.Properties['ConfigManagerErrorCode']) { $text += " problem=$($dev.ConfigManagerErrorCode)" }
    return $text
}

function Enable-VddDevice {
    param([Parameter(Mandatory)][string]$InstanceId)
    Write-VddLog "Enabling device $InstanceId"
    Enable-PnpDevice -InstanceId $InstanceId -Confirm:$false -ErrorAction Stop
}

function Disable-VddDevice {
    param([Parameter(Mandatory)][string]$InstanceId)
    Write-VddLog "Disabling device $InstanceId"
    Disable-PnpDevice -InstanceId $InstanceId -Confirm:$false -ErrorAction Stop
}

# ---------------------------------------------------------------------------
# Displays
# ---------------------------------------------------------------------------

function Get-VddDisplays {
    return @([SunshineVdd.Gdi]::GetDisplays())
}

function Format-VddDisplay {
    param($Display)
    $state = @()
    if ($Display.Attached) { $state += 'attached' } else { $state += 'detached' }
    if ($Display.Primary) { $state += 'primary' }
    return ('{0} "{1}" [{2}] {3}x{4}@{5} at ({6},{7}) monitors="{8}"' -f $Display.DeviceName, $Display.AdapterString,
        ($state -join ','), $Display.Width, $Display.Height, $Display.Frequency, $Display.X, $Display.Y, $Display.MonitorIds)
}

function Test-VddIsVirtualDisplay {
    param($Display, [string[]]$AdapterNames, [string]$MonitorIdPattern)
    if ($AdapterNames -contains $Display.AdapterString) { return $true }
    if ($MonitorIdPattern -and $Display.MonitorIds -and ($Display.MonitorIds -like "*$MonitorIdPattern*")) { return $true }
    return $false
}

# Returns the virtual displays that are attached to the desktop.
function Get-VddAttachedVirtualDisplays {
    param([string[]]$AdapterNames, [string]$MonitorIdPattern)
    return @(Get-VddDisplays | Where-Object { $_.Attached -and (Test-VddIsVirtualDisplay $_ $AdapterNames $MonitorIdPattern) })
}

# Waits until no virtual display is attached to the desktop. Returns $true when none is left.
function Wait-VddVirtualDisplayGone {
    param([string[]]$AdapterNames, [string]$MonitorIdPattern, [int]$TimeoutSeconds = 10)
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ($true) {
        if (@(Get-VddAttachedVirtualDisplays $AdapterNames $MonitorIdPattern).Count -eq 0) { return $true }
        if ((Get-Date) -ge $deadline) { return $false }
        Start-Sleep -Milliseconds 500
    }
}

# Deactivates the active display paths of the virtual display, leaving the other displays alone.
# Fallback for when the driver's device cannot be disabled. Returns the number of paths deactivated.
function Disable-VddVirtualDisplayPaths {
    param([string[]]$AdapterNames, [string]$MonitorIdPattern)
    $virtualNames = @(Get-VddAttachedVirtualDisplays $AdapterNames $MonitorIdPattern | ForEach-Object { $_.DeviceName })
    if ($virtualNames.Count -eq 0) { return 0 }
    $s = [SunshineVdd.Ccd]::Query($true)
    $deactivated = 0
    $kept = 0
    for ($i = 0; $i -lt $s.PathCount; $i++) {
        if (-not [SunshineVdd.Ccd]::IsPathActive($s, $i)) { continue }
        $gdi = [SunshineVdd.Ccd]::GetSourceGdiName($s, $i)
        if ($virtualNames -contains $gdi) {
            [SunshineVdd.Ccd]::DeactivatePath($s, $i)
            $deactivated++
            Write-VddLog "Deactivating virtual display path $gdi"
        } else {
            $kept++
        }
    }
    if ($deactivated -eq 0) { return 0 }
    if ($kept -eq 0) { throw 'The virtual display is the only active display; refusing to deactivate it' }
    $flags = [SunshineVdd.Ccd]::SDC_APPLY -bor [SunshineVdd.Ccd]::SDC_USE_SUPPLIED_DISPLAY_CONFIG -bor [SunshineVdd.Ccd]::SDC_ALLOW_CHANGES
    $r = [SunshineVdd.Ccd]::Apply($s, $flags)
    if ($r -ne 0) { throw "SetDisplayConfig(deactivate virtual display) failed with Win32 error $r" }
    return $deactivated
}

function Write-VddDisplayList {
    param([string]$Title)
    Write-VddLog $Title
    foreach ($d in Get-VddDisplays) {
        if ($d.Attached -or $d.MonitorIds) { Write-VddLog ('  ' + (Format-VddDisplay $d)) }
    }
}

function ConvertTo-VddSnapshotRecord {
    param([Parameter(Mandatory)]$Snapshot)
    return [ordered]@{
        PathCount = $Snapshot.PathCount
        ModeCount = $Snapshot.ModeCount
        Paths     = [Convert]::ToBase64String($Snapshot.Paths)
        Modes     = [Convert]::ToBase64String($Snapshot.Modes)
    }
}

function ConvertFrom-VddSnapshotRecord {
    param([Parameter(Mandatory)]$Record)
    $s = New-Object SunshineVdd.DisplayConfigSnapshot
    $s.PathCount = [uint32]$Record.PathCount
    $s.ModeCount = [uint32]$Record.ModeCount
    $s.Paths = [Convert]::FromBase64String($Record.Paths)
    $s.Modes = [Convert]::FromBase64String($Record.Modes)
    return $s
}

# Explains the Win32 errors SetDisplayConfig returns in practice.
function Get-VddWin32ErrorText {
    param([int]$Code)
    switch ($Code) {
        5 { 'ERROR_ACCESS_DENIED: this process cannot reach the input desktop, e.g. while the lock screen or a UAC prompt is showing' }
        31 { 'ERROR_GEN_FAILURE' }
        87 { 'ERROR_INVALID_PARAMETER: the layout refers to an adapter or display that no longer exists' }
        1610 { 'ERROR_BAD_CONFIGURATION' }
        default { "Win32 error $Code" }
    }
}

# Variables Sunshine sets for prep commands (src/process.cpp, proc_t::execute): the app being
# launched and the client's launch request.
$script:SunshineEnvironmentNames = @(
    'SUNSHINE_APP_ID', 'SUNSHINE_APP_NAME', 'SUNSHINE_CLIENT_NAME',
    'SUNSHINE_CLIENT_WIDTH', 'SUNSHINE_CLIENT_HEIGHT', 'SUNSHINE_CLIENT_FPS', 'SUNSHINE_CLIENT_HDR',
    'SUNSHINE_CLIENT_GCMAP', 'SUNSHINE_CLIENT_HOST_AUDIO', 'SUNSHINE_CLIENT_ENABLE_SOPS',
    'SUNSHINE_CLIENT_AUDIO_CONFIGURATION', 'SUNSHINE_CLIENT_AUDIO_SURROUND_PARAMS'
)

# Logs every SUNSHINE_* environment variable: the known ones in a fixed order ("(not set)" when
# missing, e.g. in a manual run), then any others a newer Sunshine version adds.
function Write-VddSunshineEnvironment {
    $known = @{}
    $parts = @()
    foreach ($name in $script:SunshineEnvironmentNames) {
        $known[$name] = $true
        $value = [Environment]::GetEnvironmentVariable($name)
        if ($null -eq $value) { $value = '(not set)' }
        $parts += "$name=$value"
    }
    $others = @(Get-ChildItem Env: | Where-Object { $_.Name -like 'SUNSHINE_*' -and -not $known.ContainsKey($_.Name.ToUpperInvariant()) } | Sort-Object Name)
    foreach ($o in $others) { $parts += "$($o.Name)=$($o.Value)" }
    Write-VddLog ('Sunshine environment: ' + ($parts -join ' '))
}

# Logs the session, the desktops this process can see, and whether Windows lets it change the
# display configuration (the same check Sunshine's display code uses before applying a layout).
function Write-VddDesktopAccess {
    $desk = '?'
    try { $desk = [SunshineVdd.Desk]::Describe() } catch { $desk = "unknown ($($_.Exception.Message))" }
    $r = [SunshineVdd.Ccd]::ApplyTopology([SunshineVdd.Ccd]::SDC_VALIDATE -bor [SunshineVdd.Ccd]::SDC_USE_DATABASE_CURRENT)
    $access = 'available'
    if ($r -ne 0) { $access = "unavailable ($r, $(Get-VddWin32ErrorText $r))" }
    Write-VddLog ("Session {0}, {1}; display configuration API {2}" -f [Diagnostics.Process]::GetCurrentProcess().SessionId, $desk, $access)
}

# Runs a SetDisplayConfig call. ERROR_ACCESS_DENIED means this process can't reach the input
# desktop right now, which normally clears on its own (Sunshine's own display code retries it
# too), so that error is retried for up to $AccessWaitSeconds. Returns the last Win32 error code.
function Invoke-VddSetDisplayConfig {
    param([Parameter(Mandatory)][string]$What, [Parameter(Mandatory)][scriptblock]$Call, [int]$AccessWaitSeconds = 0)
    $deadline = (Get-Date).AddSeconds($AccessWaitSeconds)
    $waited = $false
    while ($true) {
        $code = [int](& $Call)
        if ($code -ne 5 -or (Get-Date) -ge $deadline) {
            if ($waited -and $code -eq 0) { Write-VddLog "SetDisplayConfig($What) succeeded after waiting for desktop access" }
            return $code
        }
        if (-not $waited) {
            Write-VddLog "SetDisplayConfig($What) returned $(Get-VddWin32ErrorText 5); retrying for up to $AccessWaitSeconds seconds" 'WARN'
            Write-VddDesktopAccess
            $waited = $true
        }
        Start-Sleep -Seconds 2
    }
}

# Monitor device paths (stable across driver restarts and reboots, unlike adapter LUIDs) of every
# path in a snapshot, in path order. An entry is '' when its adapter no longer exists.
function Get-VddSnapshotTargets {
    param([Parameter(Mandatory)]$Snapshot)
    $targets = @()
    for ($i = 0; $i -lt $Snapshot.PathCount; $i++) { $targets += [string][SunshineVdd.Ccd]::GetTargetDevicePath($Snapshot, $i) }
    return $targets
}

# Every connected monitor, keyed by device path, with its current adapter LUID and target ID.
function Get-VddConnectedTargets {
    $all = [SunshineVdd.Ccd]::Query($false)
    $map = @{}
    for ($i = 0; $i -lt $all.PathCount; $i++) {
        if (-not [SunshineVdd.Ccd]::IsTargetAvailable($all, $i)) { continue }
        $path = [SunshineVdd.Ccd]::GetTargetDevicePath($all, $i)
        if (-not $path -or $map.ContainsKey($path)) { continue }
        $map[$path] = [pscustomobject]@{
            Luid     = [SunshineVdd.Ccd]::GetTargetAdapterLuid($all, $i)
            TargetId = [SunshineVdd.Ccd]::GetTargetId($all, $i)
            Name     = [SunshineVdd.Ccd]::GetTargetFriendlyName($all, $i)
        }
    }
    return $map
}

# Device path of the monitor at desktop position (0,0), i.e. the primary display, in a snapshot.
# $Targets supplies device paths recorded earlier; missing entries are looked up now.
function Get-VddSnapshotPrimaryTarget {
    param([Parameter(Mandatory)]$Snapshot, [string[]]$Targets = @())
    for ($i = 0; $i -lt $Snapshot.PathCount; $i++) {
        if (-not [SunshineVdd.Ccd]::IsPathActive($Snapshot, $i)) { continue }
        $x = 0; $y = 0
        if ([SunshineVdd.Ccd]::GetSourcePosition($Snapshot, $i, [ref]$x, [ref]$y) -and $x -eq 0 -and $y -eq 0) {
            if ($i -lt $Targets.Count -and $Targets[$i]) { return $Targets[$i] }
            return [string][SunshineVdd.Ccd]::GetTargetDevicePath($Snapshot, $i)
        }
    }
    return ''
}

# Device path of the current primary display, or '' if none is found.
function Get-VddPrimaryTarget {
    return (Get-VddSnapshotPrimaryTarget -Snapshot ([SunshineVdd.Ccd]::Query($true)))
}

# Matches the active paths of the layout saved in $State to the monitors that are connected now.
# Adapter LUIDs and target IDs change when a display driver restarts (the connect script restarts
# the virtual display driver to add a mode) and after a reboot, which makes the raw snapshot fail
# with ERROR_INVALID_PARAMETER. So each saved path is matched to a connected monitor by its device
# path, and its current adapter and target are looked up. Saved paths whose monitor is gone are
# left out, and so are the virtual display's paths when $DropVirtual is set and the path of the
# stream display $StreamTarget (a device path, see Resolve-VddStreamDisplay). Returns the saved
# snapshot (Saved) with, for each matched path, its index, current adapter LUID and target ID, and
# monitor device path (Indices, Luids, TargetIds, Targets), ready for Ccd.Remap.
function Get-VddSavedLayoutMatch {
    param(
        [Parameter(Mandatory)]$State,
        [string]$MonitorIdPattern,
        [string]$StreamTarget,
        [switch]$DropVirtual
    )
    $saved = ConvertFrom-VddSnapshotRecord $State.Layout
    $recorded = @()
    if ($State.PSObject.Properties['LayoutTargets'] -and $State.LayoutTargets) { $recorded = @($State.LayoutTargets) }
    if ($recorded.Count -eq 0) { Write-VddLog 'Saved state has no recorded monitor paths (older version); identifying saved paths through their saved adapters' }
    $connected = Get-VddConnectedTargets
    $indices = New-Object 'System.Collections.Generic.List[int]'
    $luids = New-Object 'System.Collections.Generic.List[long]'
    $ids = New-Object 'System.Collections.Generic.List[uint32]'
    $targets = New-Object 'System.Collections.Generic.List[string]'
    for ($i = 0; $i -lt $saved.PathCount; $i++) {
        if (-not [SunshineVdd.Ccd]::IsPathActive($saved, $i)) { continue }
        $device = ''
        if ($i -lt $recorded.Count -and $recorded[$i]) { $device = [string]$recorded[$i] }
        if (-not $device) { $device = [string][SunshineVdd.Ccd]::GetTargetDevicePath($saved, $i) }
        if (-not $device) {
            Write-VddLog "Saved path ${i}: its adapter no longer exists and no monitor path was recorded; leaving it out" 'WARN'
            continue
        }
        if ($DropVirtual -and $MonitorIdPattern -and ($device -like "*$MonitorIdPattern*")) {
            Write-VddLog "Saved path ${i} ($device) is the virtual display; leaving it out"
            continue
        }
        if ($StreamTarget -and $device -eq $StreamTarget) {
            Write-VddLog "Saved path ${i} ($device) is the stream display; leaving it out"
            continue
        }
        if (-not $connected.ContainsKey($device)) {
            Write-VddLog "Saved path ${i} ($device): monitor is not connected now; leaving it out" 'WARN'
            continue
        }
        $now = $connected[$device]
        $oldLuid = [SunshineVdd.Ccd]::GetTargetAdapterLuid($saved, $i)
        $oldId = [SunshineVdd.Ccd]::GetTargetId($saved, $i)
        if ($oldLuid -ne $now.Luid -or $oldId -ne $now.TargetId) {
            Write-VddLog ("Saved path {0} ({1}): adapter {2:X}/target {3} is now {4:X}/{5}; remapping" -f $i, $now.Name, $oldLuid, $oldId, $now.Luid, $now.TargetId)
        } else {
            Write-VddLog "Saved path ${i} ($($now.Name)): adapter and target unchanged"
        }
        $indices.Add($i); $luids.Add([long]$now.Luid); $ids.Add([uint32]$now.TargetId); $targets.Add($device)
    }
    return [pscustomobject]@{
        Saved     = $saved
        Indices   = $indices.ToArray()
        Luids     = $luids.ToArray()
        TargetIds = $ids.ToArray()
        Targets   = $targets.ToArray()
    }
}

# Device paths of the physical monitors that are connected now but not among $SavedTargets: connected
# during the stream, or connected but switched off when the layout was saved. The stream display
# $StreamTarget doesn't count as one.
function Get-VddUnsavedTargets {
    param([string[]]$SavedTargets = @(), [string]$MonitorIdPattern, [string]$StreamTarget)
    return @((Get-VddConnectedTargets).Keys | Where-Object {
            $SavedTargets -notcontains $_ -and -not ($MonitorIdPattern -and $_ -like "*$MonitorIdPattern*") -and
            -not ($StreamTarget -and $_ -eq $StreamTarget)
        } | Sort-Object)
}

# Returns $Layout plus an active path for each monitor in $Targets (device paths). A monitor gets the
# mode and position Windows remembers for the monitors connected now if that layout has the same
# primary display ($Primary); otherwise Windows picks them when the layout is applied. $Layout's own
# paths and modes are not changed. Remembered monitors are added first, so that no other monitor takes
# their display source. A monitor without a free display source is left out.
function Add-VddUnsavedTargets {
    param([Parameter(Mandatory)]$Layout, [Parameter(Mandatory)][string[]]$Targets, [string]$Primary)
    $connected = Get-VddConnectedTargets
    $remembered = $null
    try {
        $topology = [uint32]0
        $remembered = [SunshineVdd.Ccd]::QueryDatabase([ref]$topology)
        if (-not $Primary -or (Get-VddSnapshotPrimaryTarget -Snapshot $remembered) -ne $Primary) { $remembered = $null }
    } catch {
        Write-VddLog "Could not read the Windows display database layout: $($_.Exception.Message)" 'WARN'
    }
    $all = [SunshineVdd.Ccd]::Query($false)
    $added = @()
    foreach ($s in @($remembered, $all)) {
        if (-not $s) { continue }
        foreach ($target in $Targets) {
            if ($added -contains $target) { continue }
            for ($i = 0; $i -lt $s.PathCount; $i++) {
                if ($s -eq $remembered -and -not [SunshineVdd.Ccd]::IsPathActive($s, $i)) { continue }
                if ([SunshineVdd.Ccd]::GetTargetDevicePath($s, $i) -ne $target) { continue }
                if ([SunshineVdd.Ccd]::IsSourceUsed($Layout, $s, $i)) { continue }
                $how = 'with the mode and position Windows remembers'
                if ($s -eq $all) {
                    [SunshineVdd.Ccd]::ActivatePath($all, $i)
                    $how = 'with the mode and position Windows picks'
                }
                Write-VddLog "Monitor is connected but not in the layout; adding it ${how}: $($connected[$target].Name) ($target)"
                $path = [SunshineVdd.Ccd]::Remap($s, [int[]]@($i), [long[]]@($connected[$target].Luid), [uint32[]]@($connected[$target].TargetId))
                $Layout = [SunshineVdd.Ccd]::Combine($Layout, $path)
                $added += $target
                break
            }
        }
    }
    foreach ($target in $Targets) {
        if ($added -notcontains $target) {
            Write-VddLog "Monitor not in the layout has no free display source; leaving it out: $($connected[$target].Name) ($target)" 'WARN'
        }
    }
    return $Layout
}

# Applies $Layout, whose monitors are $LayoutTargets (device paths), and records it in the Windows
# display database. SetDisplayConfig switches off every monitor it is not given, so every other
# connected physical monitor is added (see Get-VddUnsavedTargets), but not the stream display
# $StreamTarget. If that doesn't work, $Layout is applied without them. Returns the last Win32 error
# code.
function Set-VddFullLayout {
    param(
        [Parameter(Mandatory)][string]$What,
        [Parameter(Mandatory)]$Layout,
        [string[]]$LayoutTargets = @(),
        [string]$MonitorIdPattern,
        [string]$StreamTarget,
        [int]$AccessWaitSeconds = 0
    )
    $flags = [SunshineVdd.Ccd]::SDC_APPLY -bor [SunshineVdd.Ccd]::SDC_USE_SUPPLIED_DISPLAY_CONFIG -bor
    [SunshineVdd.Ccd]::SDC_SAVE_TO_DATABASE -bor [SunshineVdd.Ccd]::SDC_ALLOW_CHANGES
    $r = -1
    $unsaved = @(Get-VddUnsavedTargets -SavedTargets $LayoutTargets -MonitorIdPattern $MonitorIdPattern -StreamTarget $StreamTarget)
    if ($unsaved.Count -gt 0) {
        try {
            $primary = Get-VddSnapshotPrimaryTarget -Snapshot $Layout -Targets $LayoutTargets
            $extended = Add-VddUnsavedTargets -Layout $Layout -Targets $unsaved -Primary $primary
            $call = { [SunshineVdd.Ccd]::Apply($extended, $flags) }.GetNewClosure()
            $r = Invoke-VddSetDisplayConfig -What "$What and other monitors" -Call $call -AccessWaitSeconds $AccessWaitSeconds
            if ($r -ne 0) {
                Write-VddLog "SetDisplayConfig($What and other monitors) failed: $(Get-VddWin32ErrorText $r)" 'WARN'
            } elseif ($primary -and (Get-VddPrimaryTarget) -ne $primary) {
                Write-VddLog "Adding the other connected monitors changed the primary display; applying the $What without them" 'WARN'
                $r = -1
            }
        } catch {
            Write-VddLog "Could not add the other connected monitors: $($_.Exception.Message)" 'WARN'
            $r = -1
        }
    }
    # Without access to the desktop (5) the layout alone would fail too, after another wait.
    if ($r -ne 0 -and $r -ne 5) {
        $call = { [SunshineVdd.Ccd]::Apply($Layout, $flags) }.GetNewClosure()
        $r = Invoke-VddSetDisplayConfig -What $What -Call $call -AccessWaitSeconds $AccessWaitSeconds
    }
    return $r
}

# Applies the layout saved in $State to the monitors that are connected now (see
# Get-VddSavedLayoutMatch) and turns on every other connected physical monitor (see
# Set-VddFullLayout), except the stream display $StreamTarget, which goes off. This is the layout
# from before the stream, so it is safe to remember. Returns $true when the layout was applied.
function Restore-VddSavedLayout {
    param(
        [Parameter(Mandatory)]$State,
        [string]$MonitorIdPattern,
        [string]$StreamTarget,
        [switch]$DropVirtual,
        [int]$AccessWaitSeconds = 0
    )
    $match = Get-VddSavedLayoutMatch -State $State -MonitorIdPattern $MonitorIdPattern -StreamTarget $StreamTarget -DropVirtual:$DropVirtual
    $saved = $match.Saved
    $indices = $match.Indices
    if ($indices.Count -eq 0) {
        Write-VddLog 'No saved display path matches a connected monitor; the saved layout cannot be applied' 'WARN'
        return $false
    }
    $layout = [SunshineVdd.Ccd]::Remap($saved, $match.Indices, $match.Luids, $match.TargetIds)
    # Without the stream display the saved layout may have lost its primary display.
    if ($StreamTarget) { Set-VddLayoutOrigin -Layout $layout }
    $r = Set-VddFullLayout -What 'saved layout' -Layout $layout -LayoutTargets $match.Targets -MonitorIdPattern $MonitorIdPattern -StreamTarget $StreamTarget -AccessWaitSeconds $AccessWaitSeconds
    if ($r -ne 0) {
        Write-VddLog "SetDisplayConfig(saved layout, $($indices.Count) paths) failed: $(Get-VddWin32ErrorText $r)" 'WARN'
        return $false
    }
    Write-VddLog "Restored saved display layout ($($indices.Count) of $($saved.PathCount) saved paths)"
    return $true
}

# Asks Windows to apply the last layout it remembers for the displays that are connected now,
# falling back to extending the desktop over all of them. Then turns on every connected physical
# monitor that layout leaves off, and turns off the stream display $StreamTarget. Returns $true when a
# layout was applied, even if a monitor is still off.
function Restore-VddDisplayDatabase {
    param([string]$MonitorIdPattern, [string]$StreamTarget, [int]$AccessWaitSeconds = 0)
    $database = { [SunshineVdd.Ccd]::ApplyTopology([SunshineVdd.Ccd]::SDC_APPLY -bor [SunshineVdd.Ccd]::SDC_USE_DATABASE_CURRENT) }
    $r = Invoke-VddSetDisplayConfig -What 'database current' -Call $database -AccessWaitSeconds $AccessWaitSeconds
    if ($r -ne 0) {
        Write-VddLog "SetDisplayConfig(database current) failed: $(Get-VddWin32ErrorText $r); trying extend topology" 'WARN'
        $extend = { [SunshineVdd.Ccd]::ApplyTopology([SunshineVdd.Ccd]::SDC_APPLY -bor [SunshineVdd.Ccd]::SDC_TOPOLOGY_EXTEND) }
        $r = Invoke-VddSetDisplayConfig -What 'extend' -Call $extend -AccessWaitSeconds $AccessWaitSeconds
        if ($r -ne 0) {
            Write-VddLog "SetDisplayConfig(extend) failed: $(Get-VddWin32ErrorText $r)" 'ERROR'
            return $false
        }
    }
    Write-VddLog 'Applied the Windows display database layout for the connected displays'
    try {
        $layout = [SunshineVdd.Ccd]::Query($true)
        $targets = @(Get-VddSnapshotTargets -Snapshot $layout)
        $dropStream = Test-VddStreamDisplayLeftOn -StreamTarget $StreamTarget -MonitorIdPattern $MonitorIdPattern
        if ($dropStream) {
            $layout = Get-VddLayoutWithout -Snapshot $layout -Target $StreamTarget
            $targets = @(Get-VddSnapshotTargets -Snapshot $layout)
        }
        if ($dropStream -or @(Get-VddUnsavedTargets -SavedTargets $targets -MonitorIdPattern $MonitorIdPattern -StreamTarget $StreamTarget).Count -gt 0) {
            $r = Set-VddFullLayout -What 'Windows layout' -Layout $layout -LayoutTargets $targets -MonitorIdPattern $MonitorIdPattern -StreamTarget $StreamTarget -AccessWaitSeconds $AccessWaitSeconds
            if ($r -ne 0) { Write-VddLog "Could not turn on the other connected monitors: $(Get-VddWin32ErrorText $r)" 'WARN' }
        }
    } catch {
        Write-VddLog "Could not turn on the other connected monitors: $($_.Exception.Message)" 'WARN'
    }
    return $true
}

# Makes $GdiName the primary display. Windows treats the display at desktop position (0,0) as
# primary, so this shifts the whole layout (CCD SetDisplayConfig) to put $GdiName at (0,0) and keeps
# every display's position relative to the others. Falls back to ChangeDisplaySettingsEx. The
# stream-time layout is not saved to the Windows display database (no SDC_SAVE_TO_DATABASE), so a
# stream never leaves Windows remembering it.
function Set-VddPrimaryDisplay {
    param([Parameter(Mandatory)][string]$GdiName)
    $s = [SunshineVdd.Ccd]::Query($true)
    $index = -1
    for ($i = 0; $i -lt $s.PathCount; $i++) {
        if ([SunshineVdd.Ccd]::IsPathActive($s, $i) -and ([SunshineVdd.Ccd]::GetSourceGdiName($s, $i) -ieq $GdiName)) { $index = $i; break }
    }
    $ccdError = $null
    if ($index -lt 0) {
        $ccdError = "no active display path for $GdiName"
    } else {
        $x = 0; $y = 0
        if (-not [SunshineVdd.Ccd]::GetSourcePosition($s, $index, [ref]$x, [ref]$y)) {
            $ccdError = "could not read the desktop position of $GdiName"
        } else {
            Write-VddLog "Shifting the desktop layout by ($(-$x),$(-$y)) to put $GdiName at (0,0)"
            [SunshineVdd.Ccd]::OffsetSourcePositions($s, -$x, -$y)
            $flags = [SunshineVdd.Ccd]::SDC_APPLY -bor [SunshineVdd.Ccd]::SDC_USE_SUPPLIED_DISPLAY_CONFIG -bor [SunshineVdd.Ccd]::SDC_ALLOW_CHANGES
            $r = [SunshineVdd.Ccd]::Apply($s, $flags)
            if ($r -eq 0) { return }
            $ccdError = "SetDisplayConfig failed with Win32 error $r"
        }
    }
    Write-VddLog "Setting the primary display through SetDisplayConfig failed ($ccdError); trying ChangeDisplaySettingsEx" 'WARN'
    $r = [SunshineVdd.Gdi]::SetPrimary($GdiName)
    if ($r -ne 0) {
        throw ("Making $GdiName the primary display failed: SetDisplayConfig: $ccdError; ChangeDisplaySettingsEx: {0} at step '{1}'" -f
            (Get-VddDispChangeText $r), [SunshineVdd.Gdi]::LastStep)
    }
}

# EDID-style monitor ID (manufacturer + product code, e.g. DELA0A3) from a monitor device path
# such as \\?\DISPLAY#DELA0A3#5&1a2b3c&0&UID4352#{e6f07b5f-ee97-4a90-b076-33f57bf4eaa7}.
function Get-VddMonitorIdFromPath {
    param([string]$DevicePath)
    if (-not $DevicePath) { return '' }
    $parts = $DevicePath -split '#'
    if ($parts.Count -ge 2) { return $parts[1] }
    return ''
}

# Every active physical display (any active path not driven by $VirtualGdiName and whose monitor
# does not match $MonitorIdPattern and is not the stream display $StreamTarget), with its current mode and pixel rate (width x height x refresh
# rate), sorted least demanding first. Ties are broken by monitor device path so the order never
# depends on enumeration order.
function Get-VddPhysicalDisplayCandidates {
    param([string]$VirtualGdiName = '', [string]$MonitorIdPattern, [string]$StreamTarget)
    $s = [SunshineVdd.Ccd]::Query($true)
    $gdi = @{}
    foreach ($d in Get-VddDisplays) { if ($d.Attached) { $gdi[$d.DeviceName.ToUpperInvariant()] = $d } }
    $seen = @{}
    $list = @()
    for ($i = 0; $i -lt $s.PathCount; $i++) {
        if (-not [SunshineVdd.Ccd]::IsPathActive($s, $i)) { continue }
        $source = [string][SunshineVdd.Ccd]::GetSourceGdiName($s, $i)
        if ($VirtualGdiName -and $source -ieq $VirtualGdiName) { continue }
        $target = [string][SunshineVdd.Ccd]::GetTargetDevicePath($s, $i)
        if ($MonitorIdPattern -and $target -like "*$MonitorIdPattern*") { continue }
        if ($StreamTarget -and $target -eq $StreamTarget) { continue }
        if (-not $target -or $seen.ContainsKey($target)) { continue }
        $seen[$target] = $true
        $info = $null
        if ($source -and $gdi.ContainsKey($source.ToUpperInvariant())) { $info = $gdi[$source.ToUpperInvariant()] }
        $width = 0; $height = 0; $hz = 0; $x = 0; $y = 0
        if ($info) { $width = $info.Width; $height = $info.Height; $hz = $info.Frequency; $x = $info.X; $y = $info.Y }
        $list += [pscustomobject]@{
            Target    = $target
            MonitorId = (Get-VddMonitorIdFromPath $target)
            Name      = [string][SunshineVdd.Ccd]::GetTargetFriendlyName($s, $i)
            GdiName   = $source
            Width     = $width
            Height    = $height
            Frequency = $hz
            X         = $x
            Y         = $y
            PixelRate = [long]$width * [long]$height * [long]$hz
        }
    }
    return @($list | Sort-Object -Property @{ Expression = { $_.PixelRate } }, @{ Expression = { $_.Target } })
}

function Format-VddPhysicalCandidate {
    param($Candidate)
    return ('{0} "{1}" {2} {3}x{4}@{5} at ({6},{7}) pixel rate {8} px/s [{9}]' -f $Candidate.MonitorId, $Candidate.Name,
        $Candidate.GdiName, $Candidate.Width, $Candidate.Height, $Candidate.Frequency, $Candidate.X, $Candidate.Y,
        $Candidate.PixelRate.ToString([Globalization.CultureInfo]::InvariantCulture), $Candidate.Target)
}

# Picks the one physical display to keep on while streaming. With $Preferred, the first candidate
# whose monitor ID (e.g. DELA0A3), device path, friendly name or GDI name matches it (-like, so
# wildcards work and the match ignores case) wins; otherwise, or if nothing matches, the least
# demanding display (lowest pixel rate) is kept. Returns $null when no physical display is active.
function Select-VddPhysicalDisplayToKeep {
    param([Parameter(Mandatory)][string]$VirtualGdiName, [string]$MonitorIdPattern, [string]$Preferred)
    $candidates = @(Get-VddPhysicalDisplayCandidates -VirtualGdiName $VirtualGdiName -MonitorIdPattern $MonitorIdPattern)
    if ($candidates.Count -eq 0) { return $null }
    Write-VddLog "Active physical displays, least demanding first ($($candidates.Count)):"
    foreach ($c in $candidates) { Write-VddLog ('  ' + (Format-VddPhysicalCandidate $c)) }
    if ($Preferred) {
        $match = @($candidates | Where-Object {
                $_.MonitorId -like $Preferred -or $_.Target -like $Preferred -or $_.Name -like $Preferred -or $_.GdiName -like $Preferred
            })
        if ($match.Count -gt 0) {
            if ($match.Count -gt 1) { Write-VddLog "'$Preferred' matches $($match.Count) displays; keeping the least demanding of them" 'WARN' }
            Write-VddLog "Keeping $($match[0].MonitorId) ($($match[0].Name)): matches -PhysicalDisplayToKeep '$Preferred'"
            return $match[0]
        }
        Write-VddLog "No active physical display matches -PhysicalDisplayToKeep '$Preferred'; falling back to the least demanding one" 'WARN'
    }
    Write-VddLog "Keeping $($candidates[0].MonitorId) ($($candidates[0].Name)): lowest pixel rate"
    return $candidates[0]
}

# Deactivates every active path except the one driving $KeepGdiName (moved to (0,0), so it stays
# primary) and, when $KeepTarget is given, the path to that physical monitor (a device path), which
# keeps its mode and is moved to ($KeepX, $KeepY). Returns the device paths of the monitors it
# deactivated.
function Disable-VddOtherDisplays {
    param([Parameter(Mandatory)][string]$KeepGdiName, [string]$KeepTarget = '', [int]$KeepX = 0, [int]$KeepY = 0)
    $s = [SunshineVdd.Ccd]::Query($true)
    $kept = $false
    $keptPhysical = $false
    $deactivated = @()
    for ($i = 0; $i -lt $s.PathCount; $i++) {
        if (-not [SunshineVdd.Ccd]::IsPathActive($s, $i)) { continue }
        $gdi = [SunshineVdd.Ccd]::GetSourceGdiName($s, $i)
        $name = [SunshineVdd.Ccd]::GetTargetFriendlyName($s, $i)
        $target = [string][SunshineVdd.Ccd]::GetTargetDevicePath($s, $i)
        if ($gdi -ieq $KeepGdiName -and -not $kept) {
            [SunshineVdd.Ccd]::SetSourcePosition($s, $i, 0, 0)
            $kept = $true
            Write-VddLog "Keeping $gdi ($name) active"
        } elseif ($KeepTarget -and $target -eq $KeepTarget -and -not $keptPhysical) {
            [SunshineVdd.Ccd]::SetSourcePosition($s, $i, $KeepX, $KeepY)
            $keptPhysical = $true
            Write-VddLog "Keeping $gdi ($name) active at ($KeepX,$KeepY)"
        } else {
            [SunshineVdd.Ccd]::DeactivatePath($s, $i)
            if ($target) { $deactivated += $target }
            Write-VddLog "Deactivating $gdi ($name)"
        }
    }
    if (-not $kept) { throw "Virtual display $KeepGdiName has no active path; refusing to deactivate the other displays" }
    if ($KeepTarget -and -not $keptPhysical) { throw "Physical display $KeepTarget has no active path; refusing to deactivate the other displays" }
    $flags = [SunshineVdd.Ccd]::SDC_APPLY -bor [SunshineVdd.Ccd]::SDC_USE_SUPPLIED_DISPLAY_CONFIG -bor [SunshineVdd.Ccd]::SDC_ALLOW_CHANGES
    $r = [SunshineVdd.Ccd]::Apply($s, $flags)
    if ($r -ne 0) { throw "SetDisplayConfig(deactivate other displays) failed with Win32 error $r" }
    return $deactivated
}

# Logs the layout the Windows display database holds for the monitors connected now: the layout
# Windows applies by itself when this set of monitors appears (for example when the virtual display
# is enabled). Lists each path and every connected monitor that is not active in it.
function Write-VddDatabaseLayout {
    param([string]$Title = 'Windows display database layout for the connected monitors')
    $topology = [uint32]0
    $db = [SunshineVdd.Ccd]::QueryDatabase([ref]$topology)
    $topologyNames = @{ 1 = 'internal'; 2 = 'clone'; 4 = 'extend'; 8 = 'external' }
    $topologyText = "$topology"
    if ($topologyNames.ContainsKey([int]$topology)) { $topologyText = $topologyNames[[int]$topology] }
    Write-VddLog "${Title} (topology $topologyText, $($db.PathCount) paths):"
    $active = @()
    for ($i = 0; $i -lt $db.PathCount; $i++) {
        $target = [string][SunshineVdd.Ccd]::GetTargetDevicePath($db, $i)
        $name = [string][SunshineVdd.Ccd]::GetTargetFriendlyName($db, $i)
        $isActive = [SunshineVdd.Ccd]::IsPathActive($db, $i)
        if ($isActive -and $target) { $active += $target }
        $x = 0; $y = 0; $w = 0; $h = 0
        $where = ''
        if ([SunshineVdd.Ccd]::GetSourcePosition($db, $i, [ref]$x, [ref]$y) -and [SunshineVdd.Ccd]::GetSourceSize($db, $i, [ref]$w, [ref]$h)) {
            $where = " ${w}x${h} at ($x,$y)"
        }
        $stateText = 'inactive'
        if ($isActive) { $stateText = 'active' }
        Write-VddLog ("  [{0}] {1} ({2}){3}" -f $stateText, $name, (Get-VddMonitorIdFromPath $target), $where)
    }
    $connected = Get-VddConnectedTargets
    foreach ($device in @($connected.Keys | Sort-Object)) {
        if ($active -notcontains $device) {
            Write-VddLog ("  off in this layout: {0} ({1})" -f $connected[$device].Name, (Get-VddMonitorIdFromPath $device))
        }
    }
}

# The active physical displays (see Get-VddPhysicalDisplayCandidates), keyed by monitor device path.
function Get-VddPhysicalDisplayMap {
    param([string]$VirtualGdiName = '', [string]$MonitorIdPattern, [string]$StreamTarget)
    $map = @{}
    foreach ($c in @(Get-VddPhysicalDisplayCandidates -VirtualGdiName $VirtualGdiName -MonitorIdPattern $MonitorIdPattern -StreamTarget $StreamTarget)) { $map[$c.Target] = $c }
    return $map
}

# "on, WxH@Hz at (x,y)" for an entry of Get-VddPhysicalDisplayMap, or "off" when $Candidate is $null.
function Format-VddPhysicalState {
    param($Candidate)
    if (-not $Candidate) { return 'off' }
    return ('on, {0}x{1}@{2} at ({3},{4})' -f $Candidate.Width, $Candidate.Height, $Candidate.Frequency, $Candidate.X, $Candidate.Y)
}

# The stream layout without options: every physical display from the layout saved before connect
# ($Match, from Get-VddSavedLayoutMatch -DropVirtual), with its saved mode and its saved position
# relative to the others, plus the virtual display $VirtualGdiName in its current mode. The
# virtual display goes right of the physical display whose right edge is furthest right, top edges
# aligned, so the two touch. The whole layout is then shifted so the virtual display is at (0,0),
# which makes it primary. The layout is applied without SDC_SAVE_TO_DATABASE, so Windows does not
# remember it. Throws when it cannot be built or applied.
function Set-VddStreamLayout {
    param([Parameter(Mandatory)]$Match, [Parameter(Mandatory)][string]$VirtualGdiName)
    if ($Match.Indices.Count -eq 0) { throw 'No physical display of the saved layout is connected' }
    $physical = [SunshineVdd.Ccd]::Remap($Match.Saved, $Match.Indices, $Match.Luids, $Match.TargetIds)
    $right = $null
    $top = 0
    for ($i = 0; $i -lt $physical.PathCount; $i++) {
        $x = 0; $y = 0; $w = 0; $h = 0
        if (-not [SunshineVdd.Ccd]::GetSourcePosition($physical, $i, [ref]$x, [ref]$y)) { continue }
        if (-not [SunshineVdd.Ccd]::GetSourceSize($physical, $i, [ref]$w, [ref]$h)) { continue }
        if ($null -eq $right -or ($x + $w) -gt $right) { $right = $x + $w; $top = $y }
    }
    if ($null -eq $right) { throw 'The saved layout has no desktop position for any physical display' }
    $current = [SunshineVdd.Ccd]::Query($true)
    $v = Get-VddActivePathIndex -Snapshot $current -GdiName $VirtualGdiName
    if ($v -lt 0) { throw "No active display path for $VirtualGdiName" }
    # Remapping a path onto its own adapter and target just copies it with its mode entries.
    $virtual = [SunshineVdd.Ccd]::Remap($current, [int[]]@($v), [long[]]@([SunshineVdd.Ccd]::GetTargetAdapterLuid($current, $v)),
        [uint32[]]@([SunshineVdd.Ccd]::GetTargetId($current, $v)))
    $layout = [SunshineVdd.Ccd]::Combine($physical, $virtual)
    $virtualIndex = [int]$physical.PathCount
    [SunshineVdd.Ccd]::SetSourcePosition($layout, $virtualIndex, $right, $top)
    [SunshineVdd.Ccd]::OffsetSourcePositions($layout, -$right, -$top)
    $vx = 1; $vy = 1
    if (-not [SunshineVdd.Ccd]::GetSourcePosition($layout, $virtualIndex, [ref]$vx, [ref]$vy) -or $vx -ne 0 -or $vy -ne 0) {
        throw "Could not place $VirtualGdiName at (0,0) in the stream layout"
    }
    Write-VddLog "Applying the stream layout: $($Match.Indices.Count) physical display path(s) as saved before connect, $VirtualGdiName right of them at (0,0) as primary (shifting the saved layout by ($(-$right),$(-$top)))"
    $flags = [SunshineVdd.Ccd]::SDC_APPLY -bor [SunshineVdd.Ccd]::SDC_USE_SUPPLIED_DISPLAY_CONFIG -bor [SunshineVdd.Ccd]::SDC_ALLOW_CHANGES
    $r = [SunshineVdd.Ccd]::Apply($layout, $flags)
    if ($r -ne 0) { throw "SetDisplayConfig(stream layout) failed: $(Get-VddWin32ErrorText $r)" }
}

# ---------------------------------------------------------------------------
# Stream display: a physical display (such as an HDMI dummy plug) that is streamed in place of the
# virtual display (-StreamDisplay) and is off whenever no stream is running
# ---------------------------------------------------------------------------

# Every connected monitor except the virtual display, with its device path (Target), monitor ID,
# friendly name, whether it is on, and its current mode.
function Get-VddMonitorList {
    param([string]$MonitorIdPattern)
    $active = [SunshineVdd.Ccd]::Query($true)
    $gdi = @{}
    foreach ($d in Get-VddDisplays) { if ($d.Attached) { $gdi[$d.DeviceName.ToUpperInvariant()] = $d } }
    $on = @{}
    for ($i = 0; $i -lt $active.PathCount; $i++) {
        if (-not [SunshineVdd.Ccd]::IsPathActive($active, $i)) { continue }
        $on[[string][SunshineVdd.Ccd]::GetTargetDevicePath($active, $i)] = ([string][SunshineVdd.Ccd]::GetSourceGdiName($active, $i)).ToUpperInvariant()
    }
    $connected = Get-VddConnectedTargets
    foreach ($target in @($connected.Keys | Sort-Object)) {
        if ($MonitorIdPattern -and $target -like "*$MonitorIdPattern*") { continue }
        $info = $null
        if ($on.ContainsKey($target) -and $gdi.ContainsKey($on[$target])) { $info = $gdi[$on[$target]] }
        $state = 'off'
        if ($on.ContainsKey($target)) { $state = 'on' }
        if ($info) {
            $state = "on, $($info.Width)x$($info.Height)@$($info.Frequency)"
            if ($info.Primary) { $state += ', primary' }
        }
        [pscustomobject]@{
            Target    = $target
            MonitorId = (Get-VddMonitorIdFromPath $target)
            Name      = [string]$connected[$target].Name
            State     = $state
        }
    }
}

# One line per connected monitor, for messages and the log.
function Format-VddMonitorList {
    param([object[]]$Monitors = @())
    if ($Monitors.Count -eq 0) { return '  none' }
    return (($Monitors | ForEach-Object { '  {0}  "{1}"  ({2})  {3}' -f $_.MonitorId, $_.Name, $_.State, $_.Target }) -join "`n")
}

# The connected monitors that $Name describes: a monitor ID such as IDVED11, a friendly name, or a
# monitor device path. Wildcards work and case is ignored. \\.\DISPLAYn names are not matched, because
# Windows can give them to another monitor.
function Find-VddStreamDisplay {
    param([Parameter(Mandatory)][string]$Name, [string]$MonitorIdPattern)
    return @(Get-VddMonitorList -MonitorIdPattern $MonitorIdPattern | Where-Object {
            $_.MonitorId -eq $Name -or $_.Name -eq $Name -or $_.Target -eq $Name -or
            $_.MonitorId -like $Name -or $_.Name -like $Name -or $_.Target -like $Name
        })
}

# Device path of the stream display $Name, or '' when it isn't connected. With several matches the
# first by device path is used, so that every run picks the same one.
function Resolve-VddStreamDisplay {
    param([Parameter(Mandatory)][string]$Name, [string]$MonitorIdPattern)
    $found = @(Find-VddStreamDisplay -Name $Name -MonitorIdPattern $MonitorIdPattern)
    if ($found.Count -eq 0) { return '' }
    if ($found.Count -gt 1) { Write-VddLog "-StreamDisplay '$Name' matches $($found.Count) monitors; using $($found[0].Target)" 'WARN' }
    return $found[0].Target
}

function Get-VddActiveTargets {
    return @(Get-VddSnapshotTargets -Snapshot ([SunshineVdd.Ccd]::Query($true)))
}

# Whether the stream display is on although another physical monitor is connected. When it is the only
# one it has to stay on, because Windows needs at least one active display.
function Test-VddStreamDisplayLeftOn {
    param([string]$StreamTarget, [string]$MonitorIdPattern)
    if (-not $StreamTarget -or (Get-VddActiveTargets) -notcontains $StreamTarget) { return $false }
    if (@(Get-VddUnsavedTargets -MonitorIdPattern $MonitorIdPattern -StreamTarget $StreamTarget).Count -eq 0) {
        Write-VddLog 'The stream display is the only monitor connected; leaving it on, because Windows needs one' 'WARN'
        return $false
    }
    return $true
}

# Windows treats the display at (0,0) as primary. If no display of $Layout is there, shifts the layout
# so that the one closest to it is.
function Set-VddLayoutOrigin {
    param([Parameter(Mandatory)]$Layout)
    $best = $null
    for ($i = 0; $i -lt $Layout.PathCount; $i++) {
        $x = 0; $y = 0
        if (-not [SunshineVdd.Ccd]::GetSourcePosition($Layout, $i, [ref]$x, [ref]$y)) { continue }
        $distance = [math]::Abs($x) + [math]::Abs($y)
        if ($null -eq $best -or $distance -lt $best.Distance) { $best = @{ Distance = $distance; X = $x; Y = $y } }
    }
    if ($best -and $best.Distance -gt 0) { [SunshineVdd.Ccd]::OffsetSourcePositions($Layout, -$best.X, -$best.Y) }
}

# A copy of $Snapshot's active paths without the monitor $Target (a device path).
function Get-VddLayoutWithout {
    param([Parameter(Mandatory)]$Snapshot, [Parameter(Mandatory)][string]$Target)
    $indices = New-Object 'System.Collections.Generic.List[int]'
    $luids = New-Object 'System.Collections.Generic.List[long]'
    $ids = New-Object 'System.Collections.Generic.List[uint32]'
    for ($i = 0; $i -lt $Snapshot.PathCount; $i++) {
        if (-not [SunshineVdd.Ccd]::IsPathActive($Snapshot, $i)) { continue }
        if ([SunshineVdd.Ccd]::GetTargetDevicePath($Snapshot, $i) -eq $Target) { continue }
        $indices.Add($i)
        $luids.Add([SunshineVdd.Ccd]::GetTargetAdapterLuid($Snapshot, $i))
        $ids.Add([SunshineVdd.Ccd]::GetTargetId($Snapshot, $i))
    }
    $layout = [SunshineVdd.Ccd]::Remap($Snapshot, $indices.ToArray(), $luids.ToArray(), $ids.ToArray())
    Set-VddLayoutOrigin -Layout $layout
    return $layout
}

# Turns the stream display off and makes Windows remember that. The other displays keep their state,
# unless the stream display was the only one on: then every other physical monitor is turned on.
# Returns $true when it is off, or is the only monitor connected.
function Disable-VddStreamDisplay {
    param([Parameter(Mandatory)][string]$StreamTarget, [string]$MonitorIdPattern, [int]$AccessWaitSeconds = 0)
    if (-not (Test-VddStreamDisplayLeftOn -StreamTarget $StreamTarget -MonitorIdPattern $MonitorIdPattern)) { return $true }
    $layout = Get-VddLayoutWithout -Snapshot ([SunshineVdd.Ccd]::Query($true)) -Target $StreamTarget
    if ($layout.PathCount -eq 0) {
        $r = Set-VddFullLayout -What 'other monitors' -Layout $layout -MonitorIdPattern $MonitorIdPattern -StreamTarget $StreamTarget -AccessWaitSeconds $AccessWaitSeconds
    } else {
        $flags = [SunshineVdd.Ccd]::SDC_APPLY -bor [SunshineVdd.Ccd]::SDC_USE_SUPPLIED_DISPLAY_CONFIG -bor
        [SunshineVdd.Ccd]::SDC_SAVE_TO_DATABASE -bor [SunshineVdd.Ccd]::SDC_ALLOW_CHANGES
        $call = { [SunshineVdd.Ccd]::Apply($layout, $flags) }.GetNewClosure()
        $r = Invoke-VddSetDisplayConfig -What 'stream display off' -Call $call -AccessWaitSeconds $AccessWaitSeconds
    }
    if ($r -ne 0) { Write-VddLog "SetDisplayConfig(stream display off) failed: $(Get-VddWin32ErrorText $r)" 'WARN' }
    if ((Get-VddActiveTargets) -contains $StreamTarget) { return $false }
    Write-VddLog "Turned the stream display off: $StreamTarget"
    return $true
}

# Turns the stream display on next to the displays that are on now, and waits for it to join the
# desktop. A stream display that duplicates another display gets its own part of the desktop. Windows
# remembers the result only with -Save. Returns its display (see Get-VddDisplays), or throws.
function Enable-VddStreamDisplay {
    param([Parameter(Mandatory)][string]$StreamTarget, [int]$TimeoutSeconds = 20, [int]$AccessWaitSeconds = 0, [switch]$Save)
    $display = Get-VddOwnDisplay -Target $StreamTarget
    if ($display) {
        Write-VddLog 'The stream display is already on'
        return $display
    }
    $others = Get-VddLayoutWithout -Snapshot ([SunshineVdd.Ccd]::Query($true)) -Target $StreamTarget
    $layout = Add-VddUnsavedTargets -Layout $others -Targets @($StreamTarget) -Primary (Get-VddSnapshotPrimaryTarget -Snapshot $others)
    $flags = [SunshineVdd.Ccd]::SDC_APPLY -bor [SunshineVdd.Ccd]::SDC_USE_SUPPLIED_DISPLAY_CONFIG -bor [SunshineVdd.Ccd]::SDC_ALLOW_CHANGES
    if ($Save) { $flags = $flags -bor [SunshineVdd.Ccd]::SDC_SAVE_TO_DATABASE }
    $call = { [SunshineVdd.Ccd]::Apply($layout, $flags) }.GetNewClosure()
    $r = Invoke-VddSetDisplayConfig -What 'stream display on' -Call $call -AccessWaitSeconds $AccessWaitSeconds
    $extend = $r -ne 0
    if ($extend) { Write-VddLog "SetDisplayConfig(stream display on) failed: $(Get-VddWin32ErrorText $r)" 'WARN' }
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    $extendAt = (Get-Date).AddSeconds([math]::Max(3, [int]($TimeoutSeconds / 3)))
    $extended = $false
    while ($true) {
        $display = Get-VddOwnDisplay -Target $StreamTarget
        if ($display) { return $display }
        $now = Get-Date
        if (-not $extended -and ($extend -or $now -ge $extendAt)) {
            Write-VddLog 'The stream display is not on the desktop yet; applying extend topology'
            [void][SunshineVdd.Ccd]::ApplyTopology([SunshineVdd.Ccd]::SDC_APPLY -bor [SunshineVdd.Ccd]::SDC_TOPOLOGY_EXTEND)
            $extended = $true
            continue
        }
        if ($now -ge $deadline) {
            Write-VddDisplayList 'Displays at timeout:'
            throw "The stream display did not appear on the desktop within $TimeoutSeconds seconds"
        }
        Start-Sleep -Milliseconds 500
    }
}

# The attached display (see Get-VddDisplays) that shows only on the monitor $Target, or $null when the
# monitor is off or duplicates another one.
function Get-VddOwnDisplay {
    param([Parameter(Mandatory)][string]$Target)
    $s = [SunshineVdd.Ccd]::Query($true)
    $name = ''
    $sources = @()
    for ($i = 0; $i -lt $s.PathCount; $i++) {
        if (-not [SunshineVdd.Ccd]::IsPathActive($s, $i)) { continue }
        $source = [string][SunshineVdd.Ccd]::GetSourceGdiName($s, $i)
        $sources += $source
        if ([SunshineVdd.Ccd]::GetTargetDevicePath($s, $i) -eq $Target) { $name = $source }
    }
    if (-not $name -or @($sources | Where-Object { $_ -eq $name }).Count -ne 1) { return $null }
    return (Get-VddDisplays | Where-Object { $_.Attached -and $_.DeviceName -eq $name } | Select-Object -First 1)
}

# Orders the modes a display offers ("WxH@Hz" strings, as Gdi.GetModes returns them) from the closest
# to the client's mode to the least close: every refresh rate of a resolution before the next resolution.
# Resolution: the client's own if offered. Otherwise by the detail that reaches the client once
# Sunshine has scaled the picture to fit its screen, weighted by the share of that screen the picture
# fills, less a third of the pixels that scaling throws away. That prefers 2560x1440 to 3840x2160 for
# a 3440x1440 client, for example.
# Refresh rates: the client's own first, then those above it from the lowest up, so the stream keeps its
# frame rate, then those below it from the highest down. 1 Hz below counts as equal (Windows lists
# 59.94 Hz as 59).
function Get-VddClosestModes {
    param([string[]]$Modes = @(), [Parameter(Mandatory)][int]$Width, [Parameter(Mandatory)][int]$Height, [Parameter(Mandatory)][int]$RefreshRate)
    $sizes = @{}
    foreach ($mode in $Modes) {
        if ($mode -notmatch '^(\d+)x(\d+)@(\d+)$') { continue }
        $key = "$($Matches[1])x$($Matches[2])"
        if (-not $sizes.ContainsKey($key)) { $sizes[$key] = @{ Width = [int]$Matches[1]; Height = [int]$Matches[2]; Rates = @() } }
        $sizes[$key].Rates += [int]$Matches[3]
    }
    $list = foreach ($size in $sizes.Values) {
        $area = [double]$size.Width * $size.Height
        # Doubles throughout: [math]::Min rounds when one of its arguments is an integer.
        $scale = [math]::Min([double]$Width / $size.Width, [double]$Height / $size.Height)
        $filled = $area * $scale * $scale / ([double]$Width * $Height)
        $detail = $area * [math]::Pow([math]::Min(1.0, $scale), 2)
        $rates = @($size.Rates | Sort-Object)
        $ordered = @(@($rates | Where-Object { $_ -eq $RefreshRate }) + @($rates | Where-Object { $_ -ge $RefreshRate - 1 }) +
            @($rates | Sort-Object -Descending) | Select-Object -Unique)
        [pscustomobject]@{
            Width       = $size.Width
            Height      = $size.Height
            Rates       = $ordered
            Exact       = ($size.Width -eq $Width -and $size.Height -eq $Height)
            # Rounded, so that equal scores compare as equal.
            Score       = [math]::Round(($detail * $filled - ($area - $detail) / 3) / 1000)
            Filled      = [math]::Round($filled, 3)
        }
    }
    $sorted = @($list | Sort-Object -Property @{ Expression = 'Exact'; Descending = $true }, @{ Expression = 'Score'; Descending = $true },
        @{ Expression = 'Filled'; Descending = $true }, @{ Expression = 'Width'; Descending = $true })
    return @(foreach ($size in $sorted) {
            foreach ($rate in $size.Rates) { [pscustomobject]@{ Width = $size.Width; Height = $size.Height; RefreshRate = $rate } }
        })
}

# Sets the stream display to the client's mode, or to the closest one it offers and accepts. Never
# throws for lack of a mode: at worst the display keeps the mode it has.
function Set-VddClosestMode {
    param([Parameter(Mandatory)][string]$GdiName, [Parameter(Mandatory)][int]$Width, [Parameter(Mandatory)][int]$Height, [Parameter(Mandatory)][int]$RefreshRate)
    $offered = @([SunshineVdd.Gdi]::GetModes($GdiName))
    Write-VddLog "Modes $GdiName offers: $($offered -join ', ')"
    $wanted = "${Width}x${Height}@${RefreshRate}"
    foreach ($mode in @(Get-VddClosestModes -Modes $offered -Width $Width -Height $Height -RefreshRate $RefreshRate)) {
        $text = "$($mode.Width)x$($mode.Height)@$($mode.RefreshRate)"
        $r = [SunshineVdd.Gdi]::SetMode($GdiName, $mode.Width, $mode.Height, $mode.RefreshRate, $true)
        if ($r -eq 0) { $r = [SunshineVdd.Gdi]::SetMode($GdiName, $mode.Width, $mode.Height, $mode.RefreshRate, $false) }
        if ($r -eq 0) {
            if ($text -eq $wanted) {
                Write-VddLog "Set $GdiName to $text"
            } else {
                # Only for a missing size: a missing refresh rate causes no black bars.
                $hint = if (@($offered | Where-Object { $_ -like "${Width}x${Height}@*" }).Count) { '' } else {
                    ". For an exact fit, add $wanted to this display as a custom resolution in the graphics driver's software (see TROUBLESHOOTING.md)"
                }
                Write-VddLog "$GdiName does not offer $wanted; set it to the closest mode it has: $text$hint" 'WARN'
            }
            return
        }
        Write-VddLog "Mode $text rejected ($(Get-VddDispChangeText $r)); trying the next closest" 'WARN'
    }
    Write-VddLog "$GdiName accepted no mode; it keeps the one it has" 'WARN'
}

# ---------------------------------------------------------------------------
# Display scaling (per-monitor DPI, undocumented Windows API - see Ccd.GetDpiScale)
# ---------------------------------------------------------------------------

function Get-VddActivePathIndex {
    param([Parameter(Mandatory)]$Snapshot, [Parameter(Mandatory)][string]$GdiName)
    for ($i = 0; $i -lt $Snapshot.PathCount; $i++) {
        if ([SunshineVdd.Ccd]::IsPathActive($Snapshot, $i) -and ([SunshineVdd.Ccd]::GetSourceGdiName($Snapshot, $i) -ieq $GdiName)) { return $i }
    }
    return -1
}

# Returns Minimum/Recommended/Current/Maximum scale percentages for a display.
function Get-VddDpiScale {
    param([Parameter(Mandatory)][string]$GdiName)
    $s = [SunshineVdd.Ccd]::Query($true)
    $index = Get-VddActivePathIndex -Snapshot $s -GdiName $GdiName
    if ($index -lt 0) { throw "No active display path for $GdiName" }
    $minRel = 0; $curRel = 0; $maxRel = 0
    $r = [SunshineVdd.Ccd]::GetDpiScale($s, $index, [ref]$minRel, [ref]$curRel, [ref]$maxRel)
    if ($r -ne 0) { throw "DisplayConfigGetDeviceInfo(GET_DPI_SCALE) failed with Win32 error $r" }
    $values = [SunshineVdd.Ccd]::DpiValues
    $recIndex = [math]::Abs($minRel)
    if ($maxRel -lt 0 -or ($recIndex + $maxRel) -ge $values.Count) {
        throw "Unexpected DPI scale range from Windows (minRel=$minRel, maxRel=$maxRel); the undocumented API may have changed"
    }
    if ($curRel -lt $minRel) { $curRel = $minRel }
    if ($curRel -gt $maxRel) { $curRel = $maxRel }
    return [pscustomobject]@{
        Minimum          = $values[0]
        Recommended      = $values[$recIndex]
        Current          = $values[$recIndex + $curRel]
        Maximum          = $values[$recIndex + $maxRel]
        RecommendedIndex = $recIndex
    }
}

# Sets a display's scale. The percentage is clamped to what Windows allows for the display and
# snapped to the nearest step. Returns the percentage that was applied.
function Set-VddDpiScale {
    param([Parameter(Mandatory)][string]$GdiName, [Parameter(Mandatory)][int]$Percent)
    $info = Get-VddDpiScale -GdiName $GdiName
    $values = [SunshineVdd.Ccd]::DpiValues
    $target = [math]::Min([math]::Max($Percent, $info.Minimum), $info.Maximum)
    $best = $values[0]
    foreach ($v in $values) {
        if ($v -le $info.Maximum -and [math]::Abs($v - $target) -lt [math]::Abs($best - $target)) { $best = $v }
    }
    if ($best -ne $Percent) { Write-VddLog "Scale $Percent% adjusted to $best% (allowed for ${GdiName}: $($info.Minimum)%-$($info.Maximum)%, recommended $($info.Recommended)%)" 'WARN' }
    if ($best -eq $info.Current) {
        Write-VddLog "$GdiName is already at $best% scale"
        return $best
    }
    $rel = [array]::IndexOf($values, $best) - $info.RecommendedIndex
    $s = [SunshineVdd.Ccd]::Query($true)
    $index = Get-VddActivePathIndex -Snapshot $s -GdiName $GdiName
    if ($index -lt 0) { throw "No active display path for $GdiName" }
    $r = [SunshineVdd.Ccd]::SetDpiScale($s, $index, $rel)
    if ($r -ne 0) { throw "DisplayConfigSetDeviceInfo(SET_DPI_SCALE) failed with Win32 error $r" }
    $after = Get-VddDpiScale -GdiName $GdiName
    Write-VddLog "Set $GdiName scale from $($info.Current)% to $($after.Current)%"
    return $after.Current
}

# Picks a scale for a client resolution. Built-in rules apply unless the JSON settings file at
# $ConfigPath overrides them. Returns 0 when scaling is turned off in the file.
function Get-VddScaleForResolution {
    param([Parameter(Mandatory)][int]$Width, [Parameter(Mandatory)][int]$Height, [string]$ConfigPath)
    # Rules compare against the shorter side, so a portrait mode scales like its landscape version.
    $rules = @(
        @{ minShortSide = 1600; scale = 200 },
        @{ minShortSide = 1440; scale = 150 },
        @{ minShortSide = 1200; scale = 125 },
        @{ minShortSide = 0; scale = 100 }
    )
    $exact = @{}
    $source = 'built-in rules'
    if ($ConfigPath -and (Test-Path -LiteralPath $ConfigPath)) {
        $config = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $source = $ConfigPath
        if ($config.PSObject.Properties['enabled'] -and $config.enabled -eq $false) {
            Write-VddLog "Scaling is turned off in $ConfigPath"
            return 0
        }
        if ($config.PSObject.Properties['resolutions'] -and $config.resolutions) {
            foreach ($prop in $config.resolutions.PSObject.Properties) { $exact[$prop.Name.ToLowerInvariant()] = [int]$prop.Value }
        }
        if ($config.PSObject.Properties['rules'] -and $config.rules) {
            $rules = @($config.rules | ForEach-Object { @{ minShortSide = [int]$_.minShortSide; scale = [int]$_.scale } })
        }
    }
    $key = "${Width}x${Height}"
    if ($exact.ContainsKey($key)) {
        Write-VddLog "Scale for $key from $source (exact resolution): $($exact[$key])%"
        return $exact[$key]
    }
    $short = [math]::Min($Width, $Height)
    foreach ($rule in ($rules | Sort-Object { $_.minShortSide } -Descending)) {
        if ($short -ge $rule.minShortSide) {
            Write-VddLog "Scale for $key from $source (shorter side $short >= $($rule.minShortSide)): $($rule.scale)%"
            return $rule.scale
        }
    }
    Write-VddLog "No scaling rule in $source matches $key; leaving scale unchanged" 'WARN'
    return 0
}

function Get-VddDispChangeText {
    param([int]$Code)
    switch ($Code) {
        0 { 'DISP_CHANGE_SUCCESSFUL' }
        1 { 'DISP_CHANGE_RESTART' }
        -1 { 'DISP_CHANGE_FAILED' }
        -2 { 'DISP_CHANGE_BADMODE' }
        -3 { 'DISP_CHANGE_NOTUPDATED' }
        -4 { 'DISP_CHANGE_BADFLAGS' }
        -5 { 'DISP_CHANGE_BADPARAM' }
        -6 { 'DISP_CHANGE_BADDUALVIEW' }
        -100 { 'could not read current display settings' }
        default { "code $Code" }
    }
}

# ---------------------------------------------------------------------------
# State file
# ---------------------------------------------------------------------------

function Get-VddStatePath {
    param([Parameter(Mandatory)][string]$StateDirectory)
    return (Join-Path $StateDirectory 'state.json')
}

function Read-VddState {
    param([Parameter(Mandatory)][string]$StateDirectory)
    $path = Get-VddStatePath $StateDirectory
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    return (Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json)
}

function Write-VddState {
    param([Parameter(Mandatory)][string]$StateDirectory, [Parameter(Mandatory)]$State)
    if (-not (Test-Path -LiteralPath $StateDirectory)) { New-Item -ItemType Directory -Path $StateDirectory -Force | Out-Null }
    $path = Get-VddStatePath $StateDirectory
    $json = $State | ConvertTo-Json -Depth 6
    [IO.File]::WriteAllText("$path.tmp", $json, (New-Object System.Text.UTF8Encoding($false)))
    Move-Item -LiteralPath "$path.tmp" -Destination $path -Force
}

function Remove-VddState {
    param([Parameter(Mandatory)][string]$StateDirectory)
    $path = Get-VddStatePath $StateDirectory
    if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
}

# Identifies the session a state file belongs to: its CreatedAt text, or $null when there is no
# state file. Read as text because PowerShell 7's ConvertFrom-Json turns ISO dates into DateTime.
function Get-VddStateSessionId {
    param([Parameter(Mandatory)][string]$StateDirectory)
    $path = Get-VddStatePath $StateDirectory
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    $m = [regex]::Match([IO.File]::ReadAllText($path), '"CreatedAt"\s*:\s*"([^"]*)"')
    if ($m.Success) { return $m.Groups[1].Value }
    return ''
}

# ---------------------------------------------------------------------------
# Triple-Esc recovery listener (Watch-EscapeRecovery.ps1)
# ---------------------------------------------------------------------------
# Connect-VirtualDisplay.ps1 -DisablePhysicalDisplays starts the listener as a hidden PowerShell
# process and records it in esc-listener.json in the state directory: its process ID and start time
# (so a reused process ID is never mistaken for it) and the encoded command that started it (so
# Disconnect-VirtualDisplay.ps1 can start it again after a failed restore).

function Get-VddEscapeListenerPath {
    param([Parameter(Mandatory)][string]$StateDirectory)
    return (Join-Path $StateDirectory 'esc-listener.json')
}

function ConvertTo-VddPsLiteral {
    param([AllowEmptyString()][string]$Value)
    return "'" + ($Value -replace "'", "''") + "'"
}

# Builds a -EncodedCommand value that runs $ScriptPath with $Parameters and exits with its exit code.
# Values can be strings, numbers, booleans (passed as -Name:$true) or arrays of strings.
function New-VddEncodedCommand {
    param([Parameter(Mandatory)][string]$ScriptPath, [hashtable]$Parameters = @{})
    $text = '& ' + (ConvertTo-VddPsLiteral $ScriptPath)
    foreach ($name in @($Parameters.Keys | Sort-Object)) {
        $value = $Parameters[$name]
        if ($null -eq $value) { continue }
        if ($value -is [bool]) {
            $text += " -${name}:" + $(if ($value) { '$true' } else { '$false' })
        } elseif ($value -is [array]) {
            $items = @($value | ForEach-Object { ConvertTo-VddPsLiteral ([string]$_) })
            if ($items.Count -gt 0) { $text += " -$name " + ($items -join ',') }
        } elseif ($value -is [double] -or $value -is [int]) {
            $text += " -$name " + ([string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0}', $value))
        } else {
            $text += " -$name " + (ConvertTo-VddPsLiteral ([string]$value))
        }
    }
    $text += '; exit $LASTEXITCODE'
    return [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($text))
}

# Starts the PowerShell executable this process runs in, without a window, with -EncodedCommand.
# Returns the process.
function Start-VddHiddenPowerShell {
    param([Parameter(Mandatory)][string]$EncodedCommand)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = [Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
    $psi.Arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand ' + $EncodedCommand
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    return [Diagnostics.Process]::Start($psi)
}

function Read-VddEscapeListenerRecord {
    param([Parameter(Mandatory)][string]$StateDirectory)
    $path = Get-VddEscapeListenerPath $StateDirectory
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    return (Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json)
}

# Records a listener process. The file is replaced in one step, because the listener reads it
# every second and exits when it no longer names it.
function Write-VddEscapeListenerRecord {
    param(
        [Parameter(Mandatory)][string]$StateDirectory,
        [Parameter(Mandatory)][int]$ProcessId,
        [Parameter(Mandatory)][datetime]$StartTime,
        [Parameter(Mandatory)][AllowEmptyString()][string]$EncodedCommand
    )
    if (-not (Test-Path -LiteralPath $StateDirectory)) { New-Item -ItemType Directory -Path $StateDirectory -Force | Out-Null }
    $path = Get-VddEscapeListenerPath $StateDirectory
    $record = [pscustomobject][ordered]@{
        Pid        = $ProcessId
        StartTicks = $StartTime.ToUniversalTime().Ticks.ToString([Globalization.CultureInfo]::InvariantCulture)
        StartedAt  = $StartTime.ToString('yyyy-MM-dd HH:mm:ss')
        Command    = $EncodedCommand
    }
    $tmp = "$path.tmp"
    [IO.File]::WriteAllText($tmp, ($record | ConvertTo-Json), (New-Object System.Text.UTF8Encoding($false)))
    if (Test-Path -LiteralPath $path) { [IO.File]::Replace($tmp, $path, $null) } else { [IO.File]::Move($tmp, $path) }
}

# The running process a listener record describes, or $null when it has exited (or its process ID
# now belongs to another process).
function Get-VddEscapeListenerProcess {
    param([Parameter(Mandatory)]$Record)
    $id = 0
    if (-not [int]::TryParse([string]$Record.Pid, [ref]$id) -or $id -le 0) { return $null }
    $p = Get-Process -Id $id -ErrorAction SilentlyContinue
    if (-not $p) { return $null }
    try {
        if ($p.StartTime.ToUniversalTime().Ticks.ToString([Globalization.CultureInfo]::InvariantCulture) -ne [string]$Record.StartTicks) { return $null }
    } catch {
        return $null
    }
    return $p
}

# Stops the recorded listener, if it is running, and removes its record. Never stops the calling
# process. Returns the record of the listener it stopped, or $null.
function Stop-VddEscapeListener {
    param([Parameter(Mandatory)][string]$StateDirectory, [string]$Reason = '')
    $path = Get-VddEscapeListenerPath $StateDirectory
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    $record = $null
    try {
        $record = Read-VddEscapeListenerRecord -StateDirectory $StateDirectory
    } catch {
        Write-VddLog "Triple-Esc listener record $path is unreadable; removing it: $($_.Exception.Message)" 'WARN'
    }
    $stopped = $null
    if ($record) {
        $p = Get-VddEscapeListenerProcess -Record $record
        if (-not $p) {
            Write-VddLog "Triple-Esc listener (pid $($record.Pid)) is no longer running; removing its record"
        } elseif ($p.Id -eq $PID) {
            Write-VddLog 'Triple-Esc listener record names this process; removing the record only'
        } else {
            Write-VddLog "Stopping the triple-Esc listener (pid $($p.Id))$Reason"
            try {
                Stop-Process -Id $p.Id -Force -ErrorAction Stop
                if (-not $p.WaitForExit(5000)) { Write-VddLog "Triple-Esc listener (pid $($p.Id)) has not exited yet; it exits by itself once its record is gone" 'WARN' }
                $stopped = $record
            } catch {
                Write-VddLog "Could not stop the triple-Esc listener (pid $($p.Id)): $($_.Exception.Message); it exits by itself once its record is gone" 'WARN'
                $stopped = $record
            }
        }
    }
    Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
    return $stopped
}

# Starts a listener and records it, after stopping any listener already recorded, so there is never
# more than one. Pass -ScriptPath and -Parameters for a new listener, or -EncodedCommand (from an
# earlier record) to start the same listener again. Returns the new process ID.
function Start-VddEscapeListener {
    param(
        [Parameter(Mandatory)][string]$StateDirectory,
        [string]$ScriptPath,
        [hashtable]$Parameters = @{},
        [string]$EncodedCommand
    )
    if (-not $EncodedCommand) {
        if (-not $ScriptPath -or -not (Test-Path -LiteralPath $ScriptPath)) { throw "Listener script not found: $ScriptPath" }
        $EncodedCommand = New-VddEncodedCommand -ScriptPath $ScriptPath -Parameters $Parameters
    }
    [void](Stop-VddEscapeListener -StateDirectory $StateDirectory -Reason ' to replace it')
    $p = Start-VddHiddenPowerShell -EncodedCommand $EncodedCommand
    try {
        Write-VddEscapeListenerRecord -StateDirectory $StateDirectory -ProcessId $p.Id -StartTime $p.StartTime -EncodedCommand $EncodedCommand
    } catch {
        # Without a record nothing could stop it, so don't leave it running.
        try { Stop-Process -Id $p.Id -Force -ErrorAction Stop } catch { }
        throw "Could not record the triple-Esc listener: $($_.Exception.Message)"
    }
    Write-VddLog "Started the triple-Esc listener (pid $($p.Id))"
    return $p.Id
}

# ---------------------------------------------------------------------------
# Mods (mods.json and the mods folder)
# ---------------------------------------------------------------------------

# Runs mods\<name>.ps1 for each mod turned on in mods.json for the launched app. On Disconnect it also runs mods that
# left a state file, so turning a mod off mid-stream still undoes it. Never throws: a broken mod
# must not affect the stream or the display restore.
function Invoke-VddMods {
    param(
        [Parameter(Mandatory)][ValidateSet('Connect', 'Disconnect')][string]$Phase,
        [Parameter(Mandatory)][string]$ScriptDirectory,
        [Parameter(Mandatory)][string]$StateDirectory
    )
    try {
        $configPath = Join-Path $ScriptDirectory 'mods.json'
        $modState = Join-Path $StateDirectory 'mods'
        $settings = @{}
        $names = @()
        if (Test-Path -LiteralPath $configPath) {
            try {
                $config = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
                foreach ($prop in $config.PSObject.Properties) {
                    $settings[$prop.Name] = $prop.Value
                    # Strict mode is on, so a setting that may be missing is looked up by name.
                    if ($prop.Value -isnot [System.Management.Automation.PSCustomObject]) { continue }
                    $enabled = $prop.Value.PSObject.Properties['enabled']
                    if (-not $enabled -or $enabled.Value -ne $true) { continue }
                    # "apps" limits a mod to those Sunshine apps; missing or empty means every app.
                    $apps = @($prop.Value.PSObject.Properties | Where-Object { $_.Name -eq 'apps' } | ForEach-Object { $_.Value } | Where-Object { $_ })
                    if ($apps.Count -gt 0 -and $apps -notcontains $env:SUNSHINE_APP_NAME) {
                        Write-VddLog "Mod $($prop.Name): skipped, app '$($env:SUNSHINE_APP_NAME)' is not in its apps list"
                        continue
                    }
                    $names += $prop.Name
                }
            } catch {
                Write-VddLog "Could not read ${configPath}: $($_.Exception.Message)" 'WARN'
            }
        }
        if ($Phase -eq 'Disconnect' -and (Test-Path -LiteralPath $modState)) {
            foreach ($file in @(Get-ChildItem -LiteralPath $modState -Filter '*.json')) {
                if ($names -notcontains $file.BaseName) { $names += $file.BaseName }
            }
        }
        foreach ($name in $names) {
            try {
                if ($name -notmatch '^[A-Za-z0-9][A-Za-z0-9_-]*$') { throw 'mod names can only contain letters, digits, - and _' }
                $path = Join-Path $ScriptDirectory "mods\$name.ps1"
                if (-not (Test-Path -LiteralPath $path)) { throw "$path not found" }
                if (-not (Test-Path -LiteralPath $modState)) { New-Item -ItemType Directory -Path $modState -Force | Out-Null }
                Write-VddLog "Mod ${name}: running ($Phase)"
                & $path -Phase $Phase -Settings $settings[$name] -StatePath (Join-Path $modState "$name.json") |
                    ForEach-Object { Write-VddLog "Mod ${name}: $_" }
            } catch {
                Write-VddLog "Mod $name failed (continuing without it): $($_.Exception.Message)" 'WARN'
            }
        }
    } catch {
        Write-VddLog "Could not run mods: $($_.Exception.Message)" 'WARN'
    }
}

Export-ModuleMember -Function *-Vdd*
