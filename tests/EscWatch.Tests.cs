// Unit tests for the triple-Esc counting logic in scripts/Watch-EscapeRecovery.ps1.
// Run tests/EscWatch.Tests.ps1. It compiles the script's inline C# together with this file, so
// keep this file C# 5 as well. It needs no Windows: the tests feed key events and device chains
// in directly.
using System;
using System.Collections;
using System.Collections.Generic;
using System.Reflection;
using SunshineVdd;

public static class EscWatchTests
{
    const BindingFlags Any = BindingFlags.Public | BindingFlags.NonPublic | BindingFlags.Static;
    const ushort Break = 0x01, E0 = 0x02;
    const uint WM_KEYDOWN = 0x100, WM_KEYUP = 0x101;

    // Device chains from the log of the failed retest (21:40), completed with typical USB parents.
    static readonly string[] HoltekNkro = {
        @"HID\VID_04D9&PID_0296&MI_02&Col04\9&299047a&0&0003", @"USB\VID_04D9&PID_0296&MI_02\8&1d7a9b0c&0&0002",
        @"USB\VID_04D9&PID_0296\7&3a1f2e4b&0&3", @"USB\ROOT_HUB30\4&2b5c1f7e&0&0", @"PCI\VEN_8086&DEV_7AE0&SUBSYS_00000000&REV_11\3&11583659&0&A0",
        @"ACPI\PNP0A08\0", @"ACPI_HAL\PNP0C08\0", @"ROOT\ACPI_HAL\0000" };
    static readonly string[] HoltekBoot = {
        @"HID\VID_04D9&PID_0296&MI_00\9&1c2d3e4f&0&0000", @"USB\VID_04D9&PID_0296&MI_00\8&1d7a9b0c&0&0000",
        @"USB\VID_04D9&PID_0296\7&3a1f2e4b&0&3", @"USB\ROOT_HUB30\4&2b5c1f7e&0&0", @"ACPI\PNP0A08\0", @"ROOT\ACPI_HAL\0000" };
    static readonly string[] RazerMouseKb = {
        @"HID\VID_1532&PID_0083&MI_01&Col01\9&17f599fc&0&0000", @"USB\VID_1532&PID_0083&MI_01\8&2e8a4d11&0&0001",
        @"USB\VID_1532&PID_0083\7&1b2c3d4e&0&4", @"USB\ROOT_HUB30\4&2b5c1f7e&0&0", @"ACPI\PNP0A08\0", @"ROOT\ACPI_HAL\0000" };
    static readonly string[] RazerMouseKb2 = {
        @"HID\VID_1532&PID_0083&MI_02\9&2b25b63a&0&0000", @"USB\VID_1532&PID_0083&MI_02\8&2e8a4d11&0&0002",
        @"USB\VID_1532&PID_0083\7&1b2c3d4e&0&4", @"USB\ROOT_HUB30\4&2b5c1f7e&0&0", @"ACPI\PNP0A08\0", @"ROOT\ACPI_HAL\0000" };
    static readonly string[] LibVirtualHid = { @"HID\VID_1209&PID_0002&REV_0001\2&18ea096b&0&0000", @"ROOT\LIBVIRTUALHID\0000" };
    static readonly string[] Ps2 = { @"ACPI\PNP0303\4&22f5829e&0", @"ACPI_HAL\PNP0C08\0", @"ROOT\ACPI_HAL\0000" };
    static readonly string[] Bluetooth = {
        @"HID\{00001124-0000-1000-8000-00805f9b34fb}_VID&0002046d_PID&b342&Col01\9&3b7b2a1&0&0000",
        @"BTHENUM\{00001124-0000-1000-8000-00805f9b34fb}_VID&0002046d_PID&b342\8&1a2b3c4d&0&D4F547D0A2B1_C00000000",
        @"BTH\MS_BTHBRB\7&2a5c6e9f&0&1", @"USB\VID_8087&PID_0026&MI_00\6&1c2b3a4d&0&0000", @"USB\VID_8087&PID_0026\5&aa&0&10",
        @"USB\ROOT_HUB30\4&2b5c1f7e&0&0", @"ROOT\ACPI_HAL\0000" };

    static int failures, passes;
    static uint now;

    static void Check(bool ok, string what)
    {
        if (ok) { passes++; return; }
        failures++;
        Console.WriteLine("FAIL: " + what);
    }

    static object Field(string name) { return typeof(EscWatch).GetField(name, Any).GetValue(null); }
    static void SetField(string name, object value) { typeof(EscWatch).GetField(name, Any).SetValue(null, value); }

    static void Reset(int windowMs)
    {
        ((IDictionary)Field("States")).Clear();
        ((IDictionary)Field("Devices")).Clear();
        ((IList)Field("PendingLog")).Clear();
        SetField("trigger", null);
        SetField("windowMs", (uint)windowMs);
        SetField("startTick", 0u);
        SetField("loggedEsc", 0);
        SetField("eventLimitLogged", false);
        SetField("escLimitLogged", false);
        ((IDictionary)Field("OtherKeys")).Clear();
        ((IList)Field("OtherKeyOrder")).Clear();
        EscWatch.LogAllKeys = false;
        EscWatch.KeyEvents = 0;
        EscWatch.CountedPresses = 0;
        EscWatch.InjectedPresses = 0;
        EscWatch.IgnoredPresses = 0;
        EscWatch.Triggered.Reset();
        now = 100000;
    }

    static EscKeyboard Keyboard(string[] chain)
    {
        EscKeyboard kb = new EscKeyboard();
        kb.InstanceId = chain[0];
        kb.DeviceName = @"\\?\" + chain[0].Replace('\\', '#') + "#{884b96c3-56ef-11d1-bc8c-00a0c91405dd}";
        kb.Name = "HID Keyboard Device";
        DeviceTree.Classify(kb, chain);
        return kb;
    }

    static IntPtr Add(int handle, string[] chain)
    {
        IntPtr h = new IntPtr(handle);
        ((IDictionary)Field("Devices"))[h] = Keyboard(chain);
        return h;
    }

    static void Key(IntPtr device, ushort make, ushort flags, ushort vkey)
    {
        uint message = (flags & Break) != 0 ? WM_KEYUP : WM_KEYDOWN;
        typeof(EscWatch).GetMethod("OnKey", Any).Invoke(null, new object[] { device, make, flags, vkey, message, now });
    }

    static void EscDown(IntPtr d) { Key(d, 0x01, 0, 0x1B); }
    static void EscUp(IntPtr d) { Key(d, 0x01, Break, 0x1B); }
    static void Esc(IntPtr d) { EscDown(d); now += 80; EscUp(d); }
    static void Wait(uint ms) { now += ms; }

    static bool Fired() { return EscWatch.Triggered.WaitOne(0); }

    static string Log() { return string.Join("\n", EscWatch.TakeLog()); }

    // Returns the number of failed checks.
    public static int Run()
    {
        // ---- Device classification ----
        EscKeyboard k = Keyboard(HoltekNkro);
        Check(k.IsLocal && k.Error == null, "Holtek NKRO collection is a local keyboard");
        Check(k.PhysicalDevice == @"USB\VID_04D9&PID_0296\7&3a1f2e4b&0&3", "Holtek collections group under the USB device, got " + k.PhysicalDevice);
        Check(Keyboard(HoltekBoot).PhysicalDevice == k.PhysicalDevice, "Holtek boot and NKRO interfaces share one physical device");
        Check(Keyboard(RazerMouseKb).PhysicalDevice == Keyboard(RazerMouseKb2).PhysicalDevice, "Razer mouse keyboard collections share one physical device");
        Check(Keyboard(RazerMouseKb).PhysicalDevice != k.PhysicalDevice, "the Razer mouse and the Holtek keyboard are different physical devices");
        Check(Keyboard(RazerMouseKb).Describe().Contains("local keyboard, part of USB\\VID_1532&PID_0083\\"), "describe names the physical device");
        EscKeyboard v = Keyboard(LibVirtualHid);
        Check(!v.IsLocal && v.Software == @"ROOT\LIBVIRTUALHID\0000", "libvirtualhid is a software keyboard");
        Check(v.Describe().Contains("software device below ROOT\\LIBVIRTUALHID\\0000"), "libvirtualhid description");
        EscKeyboard p = Keyboard(Ps2);
        Check(p.IsLocal && p.PhysicalDevice == Ps2[0] && p.Describe().EndsWith("(local keyboard)"), "PS/2 keyboard is local and its own physical device");
        Check(Keyboard(Bluetooth).PhysicalDevice.StartsWith(@"BTHENUM\"), "Bluetooth keyboard groups under its BTHENUM device");
        Check(Keyboard(Bluetooth).IsLocal, "Bluetooth keyboard is local");
        EscKeyboard lone = Keyboard(new string[] { @"HID\VID_1234&PID_5678\1&2&3" });
        Check(lone.IsLocal && lone.Error == "no parent device found" && lone.Describe().Contains("counts as a local keyboard"), "a keyboard without parents counts as local");
        EscKeyboard swd = Keyboard(new string[] { @"HID\VirtualKbd\1&2", @"SWD\VKBD\1" });
        Check(!swd.IsLocal, "an SWD parent makes a software keyboard");
        Check(DeviceTree.InstanceIdFromName(@"\\?\HID#VID_04D9&PID_0296&MI_02&Col04#9&299047a&0&0003#{884b96c3-56ef-11d1-bc8c-00a0c91405dd}") == HoltekNkro[0], "instance ID from the Raw Input device name");
        Check(DeviceTree.InstanceIdFromName("garbage") == "", "unrecognised device name");

        // ---- Three presses on the captain's keyboard (NKRO collection, VKey 0x1B) ----
        Reset(1500);
        IntPtr holtek = Add(11, HoltekNkro);
        Esc(holtek); Wait(250); Esc(holtek); Check(!Fired(), "two presses don't trigger"); Wait(250); Esc(holtek);
        Check(Fired(), "three quick presses trigger");
        EscTrigger t = EscWatch.TakeTrigger();
        Check(t != null && t.Description.Contains(HoltekNkro[0]) && t.Device == holtek, "trigger names the keyboard");
        Check(EscWatch.CountedPresses == 3, "three presses counted");
        string log = Log();
        Check(log.Contains("keyboard: HID Keyboard Device [" + HoltekNkro[0] + "] (local keyboard, part of"), "first input from a keyboard describes it");
        Check(log.Contains("Esc down, make 0x01 flags 0x0 vkey 0x1B message 0x100: Esc press 1 of 3 within 1500 ms"), "press 1 logged with codes and decision");
        Check(log.Contains("Esc up, make 0x01 flags 0x1 vkey 0x1B message 0x101: Esc released"), "release logged");
        Check(log.Contains("Esc press 3 of 3 within 1500 ms: restoring"), "trigger logged");
        Check(TakeTriggerIsNull(), "trigger is taken once");

        // ---- Esc reported as VKey 0xFF with scan code 0x01 ----
        Reset(1500);
        holtek = Add(11, HoltekNkro);
        for (int i = 0; i < 3; i++) { Key(holtek, 0x01, 0, 0xFF); Wait(60); Key(holtek, 0x01, Break, 0xFF); Wait(200); }
        Check(Fired(), "Esc with VKey 0xFF and scan code 0x01 counts");
        // Scan code 0x01 with E0 is not Esc.
        Reset(1500);
        holtek = Add(11, HoltekNkro);
        for (int i = 0; i < 3; i++) { Key(holtek, 0x01, E0, 0xFF); Wait(60); Key(holtek, 0x01, (ushort)(E0 | Break), 0xFF); Wait(200); }
        Check(!Fired() && EscWatch.CountedPresses == 0, "scan code 0x01 with E0 is not Esc");

        // ---- Presses split over the keyboard's collections count together ----
        Reset(1500);
        IntPtr boot = Add(10, HoltekBoot);
        holtek = Add(11, HoltekNkro);
        Esc(boot); Wait(200); Esc(holtek); Wait(200); Esc(boot);
        Check(Fired(), "presses on different collections of one keyboard count together");

        // Make on one collection, break on another: the next press is not taken for auto-repeat.
        Reset(1500);
        boot = Add(10, HoltekBoot);
        holtek = Add(11, HoltekNkro);
        for (int i = 0; i < 3; i++) { EscDown(boot); Wait(80); EscUp(holtek); Wait(200); }
        Check(Fired() && EscWatch.CountedPresses == 3, "a release on a sibling collection ends the press");

        // The same press reported by two collections counts once (overlapping and back to back).
        Reset(1500);
        boot = Add(10, HoltekBoot);
        holtek = Add(11, HoltekNkro);
        for (int i = 0; i < 2; i++) { EscDown(boot); Wait(3); EscDown(holtek); Wait(80); EscUp(boot); Wait(2); EscUp(holtek); Wait(200); }
        Check(!Fired() && EscWatch.CountedPresses == 2, "overlapping duplicate reports count once each press");
        EscDown(boot); Wait(10); EscUp(boot); Wait(8); EscDown(holtek); Wait(10); EscUp(holtek); // within one 50 ms window
        Check(Fired() && EscWatch.CountedPresses == 3, "back-to-back duplicate report counts once");
        Check(Log().Contains("Esc press reported again within 50 ms"), "duplicate logged");
        // A bouncing switch: make, break, make within a few milliseconds on one collection.
        Reset(1500);
        holtek = Add(11, HoltekNkro);
        for (int i = 0; i < 2; i++) { EscDown(holtek); Wait(4); EscUp(holtek); Wait(3); EscDown(holtek); Wait(80); EscUp(holtek); Wait(200); }
        Check(!Fired() && EscWatch.CountedPresses == 2, "switch bounce counts once per press");

        // ---- Key-ups, other keys and no-key reports ----
        Reset(1500);
        holtek = Add(11, HoltekNkro);
        Key(holtek, 0x1E, 0, 0x41); Wait(30);                 // A down
        Esc(holtek); Wait(100);
        Key(holtek, 0x1E, Break, 0x41); Wait(100);            // A released after the first Esc
        Esc(holtek); Wait(100);
        Key(holtek, 0x00, 0, 0xFF); Key(holtek, 0x00, Break, 0xFF); // empty report
        Key(holtek, 0xFF, 0, 0xFF);                           // keyboard overrun
        Wait(100);
        Esc(holtek);
        Check(Fired(), "key-ups and reports without a key don't reset the count");
        Reset(1500);
        holtek = Add(11, HoltekNkro);
        Esc(holtek); Wait(200); Esc(holtek); Wait(100);
        Key(holtek, 0x1E, 0, 0x41); Key(holtek, 0x1E, Break, 0x41); Wait(100);
        Esc(holtek);
        Check(!Fired(), "another key press resets the count");
        log = Log();
        Check(log.Contains("Esc press 1 of 3 within 1500 ms (another key pressed on this keyboard reset the earlier count of 2)"), "the reset is noted on the next Esc press");
        Check(!log.Contains("another key pressed:"), "other key events are not logged one by one by default");
        Check(EscWatch.TakeOtherKeySummary() == "2 other key events (2 from " + HoltekNkro[0] + ")", "other key events are counted per keyboard");
        Wait(200); Esc(holtek); Wait(200); Esc(holtek);
        Check(Fired(), "three presses after the reset trigger");

        // ---- The Razer mouse's keyboard collections don't disturb the keyboard ----
        Reset(1500);
        holtek = Add(11, HoltekNkro);
        IntPtr razer = Add(20, RazerMouseKb);
        IntPtr razer2 = Add(21, RazerMouseKb2);
        Esc(holtek); Wait(100);
        Key(razer, 0x2E, 0, 0x43); Key(razer, 0x2E, Break, 0x43); // a mouse button mapped to a key
        Key(razer2, 0x00, 0, 0xFF);
        Wait(100); Esc(holtek); Wait(100); Esc(holtek);
        Check(Fired(), "keys from the mouse don't reset the keyboard's count");
        Check(EscWatch.TakeTrigger().Device == holtek, "trigger comes from the keyboard");

        // ---- Auto-repeat and a lost release ----
        Reset(1500);
        holtek = Add(11, HoltekNkro);
        EscDown(holtek);
        Wait(500); EscDown(holtek);
        for (int i = 0; i < 10; i++) { Wait(33); EscDown(holtek); }
        EscUp(holtek);
        Check(!Fired() && EscWatch.CountedPresses == 1, "holding Esc counts once");
        Check(Log().Contains("Esc held down (auto-repeat): not counted"), "auto-repeat logged");
        Reset(10000);
        holtek = Add(11, HoltekNkro);
        EscDown(holtek); Wait(1300); EscDown(holtek); Wait(1300); EscDown(holtek);
        Check(Fired(), "without releases, presses 1.3 s apart count as new presses");
        Check(Log().Contains("no release seen since the previous Esc press"), "lost release logged");

        // ---- Window ----
        Reset(1500);
        holtek = Add(11, HoltekNkro);
        EscDown(holtek); EscUp(holtek); Wait(800);
        EscDown(holtek); EscUp(holtek); Wait(800);
        EscDown(holtek); EscUp(holtek);
        Check(!Fired(), "three presses spread over 1.6 s don't trigger");
        Wait(400); EscDown(holtek); EscUp(holtek);
        Check(Fired(), "the last three presses within 1.5 s trigger");

        // Tick count wrap-around.
        Reset(1500);
        holtek = Add(11, HoltekNkro);
        now = uint.MaxValue - 300;
        Esc(holtek); Wait(200); Esc(holtek); Wait(200); Esc(holtek);
        Check(Fired(), "presses across the tick count wrap-around trigger");

        // Re-arming, and a pending trigger.
        Reset(1500);
        holtek = Add(11, HoltekNkro);
        for (int i = 0; i < 3; i++) { Esc(holtek); Wait(100); }
        Check(Fired(), "first trigger");
        for (int i = 0; i < 3; i++) { Esc(holtek); Wait(100); }
        Check(Log().Contains("a restore is already pending"), "presses while a restore is pending are logged");
        EscWatch.TakeTrigger();
        Check(!Fired(), "taking the trigger re-arms");
        Wait(2000);
        for (int i = 0; i < 3; i++) { Esc(holtek); Wait(100); }
        Check(Fired(), "triggers again after re-arming");

        // ---- Input that never counts ----
        Reset(1500);
        for (int i = 0; i < 3; i++) { Esc(IntPtr.Zero); Wait(100); }
        Check(!Fired() && EscWatch.InjectedPresses == 3 && EscWatch.CountedPresses == 0, "injected Esc is ignored");
        Check(Log().Contains("no device (injected with SendInput): Esc down"), "injected input logged");
        IntPtr virt = Add(30, LibVirtualHid);
        for (int i = 0; i < 3; i++) { Esc(virt); Wait(100); }
        Check(!Fired() && EscWatch.IgnoredPresses == 3 && EscWatch.CountedPresses == 0, "libvirtualhid Esc is ignored");
        log = Log();
        Check(log.Contains("software device below ROOT\\LIBVIRTUALHID\\0000") && log.Contains("ignored: software keyboard"), "libvirtualhid logged as software");

        // ---- Diagnostic log: Esc events by default ----
        Reset(1500);
        holtek = Add(11, HoltekNkro);
        razer = Add(20, RazerMouseKb);
        Key(holtek, 0x1E, 0, 0x41); Key(holtek, 0x1E, Break, 0x41);
        Key(holtek, 0x3B, 0, 0x70); // F1
        Key(razer, 0x2E, 0, 0x43);
        Key(IntPtr.Zero, 0x1E, 0, 0x41);
        Esc(holtek);
        log = Log();
        Check(Count(log, "key event ") == 2 && log.Contains("Esc down, make 0x01"), "only Esc events are logged one by one, got " + Count(log, "key event "));
        Check(!log.Contains("vkey 0x41") && !log.Contains("vkey 0x70") && !log.Contains("typing key"), "other keys are not logged one by one");
        Check(EscWatch.TakeOtherKeySummary() == "5 other key events (3 from " + HoltekNkro[0] + ", 1 from " + RazerMouseKb[0] + ", 1 from no device (injected with SendInput))",
            "other key events are summed per keyboard");
        Check(EscWatch.TakeOtherKeySummary() == null, "the summary is cleared once taken");
        for (int i = 0; i < 600; i++) { Wait(2000); Esc(holtek); }
        log = Log();
        Check(Count(log, "key event ") == 498, "Esc events are logged up to 500, got " + Count(log, "key event "));
        Check(Count(log, "500 Esc events were logged; no more are") == 1, "Esc limit noted once");

        // ---- Diagnostic log: every key with LogAllKeys (-LogKeyEvents) ----
        Reset(1500);
        EscWatch.LogAllKeys = true;
        holtek = Add(11, HoltekNkro);
        Key(holtek, 0x1E, 0, 0x41);
        Key(holtek, 0x3B, 0, 0x70); // F1
        log = Log();
        Check(log.Contains("a typing key down (codes not logged)") && !log.Contains("vkey 0x41"), "debug: typing keys are logged without codes");
        Check(log.Contains("key down, make 0x3B flags 0x0 vkey 0x70"), "debug: other keys are logged with codes");
        for (int i = 0; i < 100; i++) { Key(holtek, 0x3B, 0, 0x70); Key(holtek, 0x3B, Break, 0x70); }
        log = Log();
        Check(Count(log, "key event ") == 48, "debug: only the first 50 key events are logged, got " + Count(log, "key event "));
        Check(Count(log, "the first 50 were logged; from now on only Esc events are") == 1, "debug: event limit noted once");
        Check(EscWatch.TakeOtherKeySummary() == "152 other key events (152 from " + HoltekNkro[0] + ")", "debug: later other key events are counted");
        Esc(holtek);
        Check(Count(Log(), "key event ") == 2, "debug: Esc events are still logged after the limit");

        Console.WriteLine(string.Format("{0} passed, {1} failed", passes, failures));
        return failures;
    }

    static bool TakeTriggerIsNull() { return EscWatch.TakeTrigger() == null; }

    static int Count(string text, string part)
    {
        int n = 0;
        for (int i = text.IndexOf(part); i >= 0; i = text.IndexOf(part, i + part.Length)) n++;
        return n;
    }
}
