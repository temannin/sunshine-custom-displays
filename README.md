# sunshine-custom-displays

Sunshine prep commands for Windows that give each Moonlight session its own virtual monitor at the
client's resolution and refresh rate, then restore the host's monitor layout when the session ends.

> Not yet tested on real hardware. If something breaks, attach the [log](#troubleshooting) to an issue.

## Prerequisites

- Windows 10 or 11 with [Sunshine](https://github.com/LizardByte/Sunshine) installed as a service.
- [Virtual Display Driver](https://github.com/VirtualDrivers/Virtual-Display-Driver/releases/latest),
  listed under **Device Manager > Display adapters**.
- In Sunshine, leave `output_name` unset and `dd_configuration_option = disabled`.

## Quickstart

Run one command in PowerShell on the host. Rerun with a different option to switch modes or update.

```powershell
# Default: keep all physical monitors on
irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/install.ps1 | iex

# Keep one physical monitor on, turn the rest off
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/install.ps1))) -KeepOnePhysicalDisplay

# Turn every physical monitor off (see the warning below); press Esc 3x at the host to get them back
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/install.ps1))) -DisablePhysicalDisplays

# Uninstall (quit the running app first)
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/install.ps1))) -Uninstall
```

That's the whole setup. The installer adds a global prep command to Sunshine and restarts it, so
there is nothing to configure in Sunshine and no new app to add. Open Moonlight on the client and
start any app on the host, such as Desktop. The virtual display turns on at the client's
resolution and refresh rate and becomes primary for the stream.

**End each session with Quit App in Moonlight** so the layout is restored. Closing Moonlight or
losing the connection leaves the session and virtual display running.

## Choosing the monitor to keep

`-KeepOnePhysicalDisplay` keeps the monitor with the lowest pixel rate. To pick one, pass
`-PhysicalDisplayToKeep` instead (it implies keep-one mode):

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/install.ps1))) -PhysicalDisplayToKeep DELA0A3
```

Use a monitor ID, friendly name, device path, or display name such as `\\.\DISPLAY2`. Wildcards
work and case is ignored. The log lists candidates under `Active physical displays, least demanding first`.

## Recovery if the screens stay dark

`-DisablePhysicalDisplays` can leave the host with no local screen if restoring fails. Only use it if
you can reach the host from another device. To recover:

1. Press **Esc three times quickly** on the host's keyboard (unlock the host first; the lock screen
   blocks it). Keys sent from the Moonlight client don't count.
2. Trigger undo: **Quit App** in Moonlight, or **Troubleshooting > Force Close** in the Sunshine web UI
   (`https://<host-ip>:47990`).
3. In an elevated PowerShell window on the unlocked host desktop, run:

   ```powershell
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:ProgramData\SunshineVirtualDisplay\Disconnect-VirtualDisplay.ps1" -DisableDriver
   ```

4. Press **Win+P** and select **PC screen only**.
5. Last resort: disable **Virtual Display Driver** in Device Manager (Safe Mode if needed) and restart.

## Display scaling

Scaling on the virtual display follows `C:\ProgramData\SunshineVirtualDisplay\scaling.json`
(kept across updates; see the [defaults](scripts/scaling.json)). Map exact resolutions in
`resolutions`, e.g. `{ "2560x1600": 150 }`; otherwise the largest matching `minShortSide` rule
applies. Set `"enabled": false` to turn it off, or add `-Scale <percent>` or `-NoScaling` to the
do command.

## Troubleshooting

- **Logs:** `C:\ProgramData\SunshineVirtualDisplay\logs\sunshine-vdd.log` (previous: `.log.1`).
  Sunshine's log is on its web UI **Troubleshooting** page.
- **Wrong screen streamed:** check the Sunshine settings under [Prerequisites](#prerequisites).
- **Virtual display missing or wrong mode:** make sure it isn't set to **Disconnect this display**
  in **Settings > System > Display**; check the log for offered modes and `vdd_settings.xml`.
- **A physical monitor stays off in default mode:** while streaming, select it in
  **Settings > System > Display**, choose **Extend these displays**, and **Keep changes** once.
- **Layout not restored:** look for `===== Disconnect-VirtualDisplay start =====` in the log. On
  `ERROR_ACCESS_DENIED`, unlock the host or dismiss UAC, then follow [Recovery](#recovery-if-the-screens-stay-dark).

Parameters, uninstall details, and internals are in [AGENTS.md](AGENTS.md).
