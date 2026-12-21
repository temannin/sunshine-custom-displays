# sunshine-custom-displays

Sunshine prep commands for Windows that give each Moonlight app session its own virtual monitor.
The scripts make it the primary display and request the client's resolution and refresh rate, so a
phone, tablet, laptop, handheld, or TV can stream a desktop that fits its screen. When you quit the
app, the scripts remove the virtual display and restore the host's previous monitor layout.

> The scripts have yet to be tested on real hardware. If you encounter a problem, include the
> log when you open an issue. See [Troubleshooting](#troubleshooting).

## Prerequisites

- Windows 10 or 11 with [Sunshine](https://github.com/LizardByte/Sunshine) installed as a service.
- [Virtual Display Driver](https://github.com/VirtualDrivers/Virtual-Display-Driver/releases/latest)
  installed. Check that **Virtual Display Driver** appears under **Device Manager > Display adapters**.
- In Sunshine, leave the capture display (`output_name`) unset so Sunshine captures the primary
  display. Leave `dd_configuration_option = disabled` so Sunshine leaves display setup to the scripts.

## Three ways to run

Choose a mode and run its installer command in PowerShell on the host. Approve the administrator
prompt if it appears. The installer copies the scripts to `C:\ProgramData\SunshineVirtualDisplay`
by default, backs up an existing `sunshine.conf` before editing it, and restarts Sunshine when the prep-command
entry changes. You can rerun the installer to update the scripts or switch modes.

### Default — keep all physical monitors on

Choose this if you want the host's physical monitors available while streaming. When you start an
app, the virtual display becomes primary. If Windows switches off a previously active physical
monitor when the virtual display appears, the script attempts to turn it back on. When you
[quit the app](#ending-the-session), it removes the virtual display and restores the saved layout.

```powershell
irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/install.ps1 | iex
```

The scripts normally apply stream layouts temporarily. If Windows still applies an older remembered
layout that switches off a physical monitor, start a stream in default mode. While the virtual
display is active, open **Settings > System > Display**, select the physical monitor, and choose
**Extend these displays** and **Keep changes** once to update the layout Windows remembers.

### Keep one physical monitor on — `-KeepOnePhysicalDisplay`

Choose this if you want one usable screen at the host while streaming. When you start an app,
the virtual display becomes primary, one active physical monitor stays on beside it at its existing
resolution and refresh rate, and the other displays turn off. If no physical monitor is active,
there is none to keep. When you
[quit the app](#ending-the-session), the saved layout is restored, including the connected monitors
that were turned off.

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/install.ps1))) -KeepOnePhysicalDisplay
```

By default, the script keeps the monitor with the lowest pixel rate (width × height × refresh rate).
To choose a specific monitor, pass `-PhysicalDisplayToKeep`, which also enables this mode.

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/install.ps1))) -PhysicalDisplayToKeep DELA0A3
```

Replace `DELA0A3` with the monitor ID, friendly name, device path, or Windows display name
(such as `\\.\DISPLAY2`). Wildcards work, and matching ignores case. The log lists the available
values under `Active physical displays, least demanding first`. If no active monitor matches, the
script keeps the one with the lowest pixel rate.

### Turn off every physical monitor

Choose `-DisablePhysicalDisplays` if you want every physical screen dark while streaming and
have a way to access the host from another device. When you start an app, only the virtual display stays active. When you
[quit the app](#ending-the-session), the undo command removes the virtual display and restores the
saved layout. If restoration fails, all physical screens can stay dark and leave you unable to use
the host locally. This option cannot be combined with either keep-one option.

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/install.ps1))) -DisablePhysicalDisplays
```

If the screens stay dark:

1. If the app is still running, use **Quit App** in Moonlight or **Troubleshooting > Force Close**
   in the Sunshine web UI to trigger undo. From another device, use the host's address at
   `https://<host-ip>:47990` if the UI is reachable.
2. If undo failed, unlock the host and run the command below from an elevated PowerShell window
   in the host's desktop session. It retries restoration from saved state, or disables the
   virtual device and asks Windows to restore its remembered layout if the state file is missing.
   Adjust the path if you installed the scripts in a custom directory.

   ```powershell
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:ProgramData\SunshineVirtualDisplay\Disconnect-VirtualDisplay.ps1" -DisableDriver
   ```

3. At the host, try **Win+P** and select **PC screen only**. As a last resort, disable **Virtual
   Display Driver** under **Device Manager > Display adapters** (in Safe Mode if needed) and restart.

## Ending the session

Set your preferred resolution and frame rate in Moonlight, then launch an app. To restore the
host's displays when you're finished, open the running app's menu in Moonlight and choose **Quit
App**. You can also use **Troubleshooting > Force Close** in the Sunshine web UI
(`https://localhost:47990` on the host).

Closing Moonlight or losing the connection leaves the Sunshine app session running and the
virtual display active. Reconnect to resume the session or use one of the quit actions to end it.

## Display scaling

The connect script adjusts Windows scaling on the virtual display for high-resolution clients.
When the session ends, the undo command tries to restore the previous scale.

Edit `C:\ProgramData\SunshineVirtualDisplay\scaling.json` to customize scaling. The installer
preserves this file on updates. Add a resolution to `resolutions` for an exact match, for example
`"resolutions": { "2560x1600": 150, "3840x2160": 200 }`. Otherwise the script uses the largest
`minShortSide` threshold in `rules` that the shorter side of the client's resolution meets. The
[default rules](scripts/scaling.json) also apply if the file is missing.

Set `"enabled": false` to turn off scaling from the file. In Sunshine's do command,
`-Scale <percent>` overrides the file and `-NoScaling` skips scaling entirely. Windows limits
the scale steps for each monitor, so the script rounds to the nearest allowed step. If applying
scaling fails, the stream starts at the existing scale.

## Uninstall

Quit the running app first so Sunshine can restore the displays. Then run:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/install.ps1))) -Uninstall
```

The uninstaller attempts to restore a recorded session, removes this project's prep-command
entry, and deletes the installed scripts and state. It keeps logs and `scaling.json`. Modes
added to `vdd_settings.xml` stay in place. When the scripts first modify that file, they save a
copy alongside it as `vdd_settings.xml.sunshine-backup`.

## Troubleshooting

- **Find the logs.** Open `C:\ProgramData\SunshineVirtualDisplay\logs\sunshine-vdd.log`.
  The previous log is `sunshine-vdd.log.1`. Sunshine's own log is on the web UI's
  **Troubleshooting** page.
- **Administrator rights are required.** Enable **Run as administrator** on the prep-command
  entry in Sunshine. The installer sets this by default.
- **Driver or settings file missing.** Check Device Manager for the driver. If you use a
  different device name, hardware ID, or settings path, see the [parameter reference](AGENTS.md#prep-command-parameters).
- **Virtual display missing or showing the wrong mode.** In **Settings > System > Display**,
  check whether the virtual display is set to **Disconnect this display**. If it is slow to
  appear, increase `-DisplayWaitSeconds` on the do command. For a rejected mode, check the log
  for the modes offered and verify that the requested mode is in `vdd_settings.xml`.
- **The stream shows the wrong screen.** Clear Sunshine's capture display setting
  (`output_name`) and check that `dd_configuration_option` is set to `disabled`.
- **Text is tiny or huge on the client.** Check the log for the scale the script chose and adjust
  [the scaling rules](#display-scaling). If Windows rejects the change, set the scale in
  **Settings > System > Display** while streaming and add `-NoScaling` to the do command.
- **The virtual display stays on or the normal layout is missing.** Quit the app and look
  for `===== Disconnect-VirtualDisplay start =====` in the log. If undo reports
  `ERROR_ACCESS_DENIED`, dismiss any UAC prompt or unlock the host before retrying.
  Follow the [recovery steps](#turn-off-every-physical-monitor) if the layout
  is still missing.

See [AGENTS.md](AGENTS.md) for implementation details, parameters, and contributor testing.
