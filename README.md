# sunshine-custom-displays

Sunshine prep-command scripts for Windows. When a Moonlight client connects, they switch the host
to a [Virtual Display Driver](https://github.com/VirtualDrivers/Virtual-Display-Driver) monitor
that uses the client's own resolution and refresh rate. When you quit the app in Moonlight, they
turn the virtual display off and restore your normal monitor setup.

Any Moonlight client (phone, tablet, laptop, handheld or TV) then gets a picture that fills its
screen at its own resolution and aspect ratio, instead of the PC monitor's picture scaled down
with black bars. For example, a 4:3 tablet at 2732x2048 gets a 2732x2048 desktop rather than a
letterboxed 16:9 one.

> **Status:** these scripts have not yet been tested on real hardware. Please open an issue with
> the log file (see [Troubleshooting](#troubleshooting)) if something goes wrong.

## Quickstart

1. **Install Virtual Display Driver** from its
   [latest release](https://github.com/VirtualDrivers/Virtual-Display-Driver/releases/latest)
   (Virtual Driver Control or the driver-only zip). Check that **Virtual Display Driver** appears
   under **Device Manager > Display adapters**.
2. **Run the installer** in PowerShell. It asks for administrator rights once:

   ```powershell
   irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/install.ps1 | iex
   ```

   It copies the scripts to `C:\ProgramData\SunshineVirtualDisplay`, adds the do/undo prep
   command to Sunshine's `sunshine.conf` (keeping your other prep commands and saving a backup),
   and restarts the Sunshine service.
3. **Connect from your client.** In Moonlight's settings, set the resolution to the device's
   native resolution (or any resolution you want) and choose a frame rate. Then start any app. The
   host switches to a virtual display with that exact mode and streams it.
4. **Quit the app when you're done**: in Moonlight, open the running app's menu (right-click,
   long-press or tap it, depending on the client) and choose **Quit App**. This turns the virtual
   display off and brings your normal displays back. Just closing the stream on the client only
   disconnects. The app keeps running on the host and the virtual display stays on. See
   [Ending the session](#ending-the-session).

By default the physical monitors stay on while streaming. To turn them off, run the installer with
one of these options (see [Physical monitors while streaming](#physical-monitors-while-streaming)):

```powershell
# Keep one physical monitor on (the least demanding one) and turn the others off
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/install.ps1))) -KeepOnePhysicalDisplay
# Turn every physical monitor off
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/install.ps1))) -DisablePhysicalDisplays
```

## How it works

Sunshine runs *global prep commands* around every app it streams. It runs the **do** command
when an app is launched and the **undo** command when that app is quit (see
[Ending the session](#ending-the-session)). It passes the client's requested mode in the
`SUNSHINE_CLIENT_WIDTH`, `SUNSHINE_CLIENT_HEIGHT` and `SUNSHINE_CLIENT_FPS` environment variables.
Both scripts log every `SUNSHINE_*` variable Sunshine sets (app ID and name, client name, mode,
HDR, gamepad mask, host audio, SOPS, and audio configuration) at the start of each run, so the log
shows which client asked for what.

`Connect-VirtualDisplay.ps1` (do):

1. Saves the current display layout (through Windows' `QueryDisplayConfig`), the device path of
   each monitor in it, and whether the driver's device was enabled to
   `C:\ProgramData\SunshineVirtualDisplay\state\state.json`.
2. Adds `WIDTHxHEIGHT@FPS` to the driver's `vdd_settings.xml` if that mode is missing. The driver
   reads this file only when it starts, so if the file changes the script restarts the device.
3. Enables the **Virtual Display Driver** device, then waits for its monitor to join the desktop.
4. Sets the virtual monitor to the requested mode (`ChangeDisplaySettingsEx`) and makes it the
   primary display, so Sunshine captures it. Without options, it also checks that every physical
   monitor that was on before is still on, and turns any that Windows switched off back on (see
   [Physical monitors while streaming](#physical-monitors-while-streaming)).
5. With `-DisablePhysicalDisplays`, turns off every other display. With `-KeepOnePhysicalDisplay`,
   turns off every physical display but one (`SetDisplayConfig`). See
   [Physical monitors while streaming](#physical-monitors-while-streaming).
6. Sets the virtual display's Windows scaling to suit the client's resolution, for example 200% for
   a client whose shorter side is 1600 pixels or more (see [Display scaling](#display-scaling)).

None of these changes are saved to the Windows display database (the layouts Windows remembers for
each set of connected monitors), so a stream never leaves Windows remembering a layout with a
monitor turned off.

If any step fails, the script puts the saved layout back and disables the device again if it
was disabled before, so the physical monitor stays usable. It then exits with code 1, so Sunshine
cancels the launch. You can use `-ContinueOnError` to stream the physical display instead.
Scaling is the exception: if it fails, the script logs a warning and the stream goes ahead at the
scale Windows chose.

`Disconnect-VirtualDisplay.ps1` (undo):

1. Puts the virtual display's previous scale back.
2. Disables the **Virtual Display Driver** device, which removes the virtual monitor. It does this
   even if the device was enabled before the stream. Pass `-KeepDriverEnabled` to leave it on. It
   then waits for the virtual monitor to leave the desktop. This comes before any layout change,
   because disabling the device works even when Windows refuses layout changes.
3. Applies the saved layout to the physical monitors. Windows gives display adapters new IDs when
   a driver restarts (the connect script restarts the virtual display driver to add a new mode) and
   after a reboot. So the script matches each saved monitor to a connected one by its device path
   and updates the IDs before applying the layout. The virtual monitor and any monitor that is no
   longer connected are left out.
4. If that fails, Windows applies the layout it remembers for the displays that are still
   connected. With the virtual display gone, that is your normal desktop.
5. Checks the result: no virtual display is left on the desktop, the monitor that was primary
   before the stream is primary again, and every monitor that the connect script turned off (and
   that is still connected) is back on.

If Windows denies a layout change with `ERROR_ACCESS_DENIED` (error 5), the script retries for up
to `-DesktopAccessWaitSeconds` (default 30). That error means the script can't reach the active
desktop, for example while the lock screen or a UAC prompt is showing.

If any step fails, the script exits with code 1 and keeps the saved state, so the next run can try
again. The log records each step, the device status before and after it is disabled, which saved
monitors were matched, and which desktop the script ran on.

The scripts use only built-in Windows APIs (`user32` display functions through `Add-Type`) and
the built-in `PnpDevice` PowerShell module. They need no third-party tools and work in Windows
PowerShell 5.1 and PowerShell 7.

## Ending the session

Sunshine runs the undo command only when the app *session* ends, not when the client disconnects.
In Sunshine's source (`proc_t::terminate()` in `src/process.cpp`), undo runs when:

- you quit the app from Moonlight (**Quit App**),
- you close the app in the Sunshine web UI (**Troubleshooting > Force Close**),
- a client starts a different app (Sunshine quits the running one first),
- Sunshine stops or restarts, or
- the app's own process exits. The default **Desktop** app has no process, so it never ends by
  itself.

When the stream just stops (you close it on the client, switch away from Moonlight, or lose the
network), Sunshine only pauses the app. It doesn't run undo, and the virtual display stays on so
that you can resume where you left off. Some Moonlight clients (iOS and iPadOS, for example) have no
setting that quits the app when the stream ends. To end the session:

1. In Moonlight, open the host's app list.
2. Open the menu of the app that is still running (right-click, long-press or tap it) and choose
   **Quit App**.

If you're away from the client, use **Force Close** on the **Troubleshooting** page of the Sunshine web
UI (`https://localhost:47990`), or restart the Sunshine service.

## Physical monitors while streaming

Without options, the connect script leaves every physical monitor on; the virtual display is
added next to them and becomes the primary display.

When the virtual monitor appears, Windows applies the layout it remembers for that set of monitors,
and that layout can have a physical monitor turned off (for example one remembered from a stream
with `-KeepOnePhysicalDisplay`). The log shows this as `Displays after the virtual display
appeared` and `Windows display database layout for the connected monitors`. The connect script
then applies the layout saved before the stream to the physical monitors (their modes and their
positions relative to each other) and puts the virtual display to the right of them, top edges
aligned, as the primary display. The log has a `Physical display ...: before ...; after ...` line
for each physical monitor, and a warning if one is still off.

Two options turn physical monitors off for the stream. They can't be combined: the installer and the connect script stop with an error if
both are given.

- `-KeepOnePhysicalDisplay` keeps exactly one physical monitor on and turns the others off. By
  default it keeps the **least demanding** monitor: the one with the lowest pixel rate (width x
  height x refresh rate of its current mode). If two monitors tie, the one whose monitor device
  path sorts first is kept, so the choice is always the same. The log lists every active monitor
  with these numbers and says which one was kept and why. For example, with a 1920x1080 monitor at
  59 Hz and a 2560x1440 monitor at 144 Hz, the first one (122,342,400 px/s against 530,841,600
  px/s) stays on.

  The kept monitor keeps its mode (resolution and refresh rate). It is moved right next to the
  virtual display, on the side it was on, with the top edges aligned, so the mouse can always reach
  it. The virtual display stays primary.

  To choose the monitor yourself, add `-PhysicalDisplayToKeep <name>` (this implies
  `-KeepOnePhysicalDisplay`). The name is matched, ignoring case, against each monitor's ID (the
  manufacturer and product code from its EDID, such as `DELA0A3`), its monitor device path, its
  friendly name (as shown in **Settings > System > Display > Advanced display**), or its Windows
  name (`\\.\DISPLAY2`). Wildcards work (`DEL*`). The log line
  `Active physical displays, least demanding first` shows these values for each monitor. If no
  connected, active monitor matches, the script logs a warning and keeps the least demanding one.

  ```powershell
  & ([scriptblock]::Create((irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/install.ps1))) -PhysicalDisplayToKeep DELA0A3
  ```

  This avoids the lockout that `-DisablePhysicalDisplays` can cause: if the layout isn't restored
  after the stream, one monitor is still on and usable at the PC.
- `-DisablePhysicalDisplays` turns off every display except the virtual one. If the restore then
  fails, every physical monitor stays dark until you recover.

The disconnect script turns every monitor that was switched off back on: they are all part of the
layout saved when the stream started, which it restores. It also checks that each of them is on
again, and exits with code 1 (keeping the saved state for a retry) if one is still off.

If the monitors don't come back:

- Use **Force Close** on the **Troubleshooting** page of the Sunshine web UI
  (`https://localhost:47990`, reachable from another device on your network) to end the session,
  which runs the undo command again.
- At the PC, even with no picture, press **Win+X**, then **A** (and **Alt+Y** for the UAC prompt) to
  open an elevated terminal, then type
  `& "$env:ProgramData\SunshineVirtualDisplay\Disconnect-VirtualDisplay.ps1" -DisableDriver` and
  press **Enter**. **Win+P** and choosing **PC screen only** also brings back the physical
  monitors.

## Display scaling

A high-resolution client, such as a tablet, a high-DPI laptop or a 4K TV, shows tiny text at 100%
scaling. After setting
the mode, the connect script picks a Windows scale from the client's resolution and applies it to
the virtual display straight away. The disconnect script puts the previous scale back.

The script looks for a scale in this order:

1. `-Scale <percent>` on the do command line.
2. An exact match in `resolutions` in `scaling.json`.
3. The first entry in `rules` whose `minShortSide` is no larger than the client's shorter side
   (the height in landscape). The script uses the shorter side, so a portrait mode gets the same
   scale as its landscape version.

The installer puts a default `scaling.json` in `C:\ProgramData\SunshineVirtualDisplay` and never
overwrites it on later runs, so your edits survive updates:

```json
{
    "enabled": true,
    "resolutions": {},
    "rules": [
        { "minShortSide": 1600, "scale": 200 },
        { "minShortSide": 1440, "scale": 150 },
        { "minShortSide": 1200, "scale": 125 },
        { "minShortSide": 0, "scale": 100 }
    ]
}
```

- Add an entry under `resolutions` to give one resolution its own scale, whichever client asks
  for it. For example, `"resolutions": { "2560x1600": 150, "3840x2160": 200 }`. Entries take
  precedence over `rules`.
- Edit `rules` to change the defaults for every client. If the file is missing, the script uses
  these same rules.
- Set `"enabled": false`, or add `-NoScaling` to the do command, to leave scaling alone.

The available steps are 100, 125, 150, 175, 200, 225, 250, 300, 350, 400, 450 and 500%. Windows also
sets a maximum for each display. The script rounds a requested scale to the nearest step it allows
and logs any change.

> **Caveat:** Windows has no documented API for setting per-monitor scaling. The script uses the
> undocumented `DisplayConfigGetDeviceInfo`/`DisplayConfigSetDeviceInfo` info types `-3` and `-4`
> that the Settings app uses, with the struct layout taken from the open-source
> [SetDPI](https://github.com/imniko/SetDPI) tool. A Windows update could change or break this. If
> the call fails, the log shows a warning and the stream starts anyway. Some apps that are already
> open only pick up the new scale after a restart.

## Prerequisites

- Windows 10 or 11 with [Sunshine](https://github.com/LizardByte/Sunshine) installed as a service
  (the default installer setup).
- [Virtual Display Driver](https://github.com/VirtualDrivers/Virtual-Display-Driver) installed.
  The scripts find it by hardware ID `Root\MttVDD` or the device name **Virtual Display Driver**
  and read its settings from `C:\VirtualDisplayDriver\vdd_settings.xml`. If the registry value
  `HKLM\SOFTWARE\MikeTheTech\VirtualDisplayDriver\VDDPATH` is set, they use the folder it names
  instead, as the driver does.
- The driver device can start out enabled or disabled. The connect script enables it, and the
  disconnect script disables it, so Windows only sees the virtual monitor during a stream. If you
  need the virtual monitor outside streams (for example, on a headless host), add
  `-KeepDriverEnabled` to the undo command.
- In Sunshine, leave the capture display **unset** (`output_name`), so Sunshine streams the primary
  display. Leave the display device options off (`dd_configuration_option = disabled`, the default)
  so they don't change the display configuration that the scripts just set up.

## Installation

### One-liner (recommended)

```powershell
irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/install.ps1 | iex
```

Running it again updates the scripts and the prep-command entry without adding a second one.
Installer options (use the `& ([scriptblock]::Create((irm ...)))` form shown above to pass them):

| Option | Effect |
| --- | --- |
| `-DisablePhysicalDisplays` | Adds `-DisablePhysicalDisplays` to the do command. |
| `-KeepOnePhysicalDisplay` | Adds `-KeepOnePhysicalDisplay` to the do command. Can't be combined with `-DisablePhysicalDisplays`. |
| `-PhysicalDisplayToKeep <name>` | Adds `-KeepOnePhysicalDisplay -PhysicalDisplayToKeep "<name>"` to the do command. |
| `-SunshineConfigPath <path>` | Path to `sunshine.conf`. By default the installer finds it from the `SunshineService` install folder, then tries `C:\Program Files\Sunshine\config\sunshine.conf`. |
| `-Ref <branch/tag/commit>` | Downloads the scripts from a specific version (default `main`). |
| `-InstallDirectory <path>` | Folder for the scripts (default `C:\ProgramData\SunshineVirtualDisplay`). |
| `-NoServiceRestart` | Skips restarting Sunshine. You need to restart it yourself afterwards. |
| `-Uninstall` | Removes the setup (see [Uninstall](#uninstall)). |

The installer recognises its own entry by the script names `Connect-VirtualDisplay.ps1` and
`Disconnect-VirtualDisplay.ps1` and never edits other `global_prep_cmd` entries. Before every
change it saves a timestamped backup as `sunshine.conf.bak-YYYYMMDD-HHMMSS` next to the original.

### Manual

1. Copy `scripts\SunshineVdd.psm1`, `scripts\Connect-VirtualDisplay.ps1`,
   `scripts\Disconnect-VirtualDisplay.ps1` and `scripts\scaling.json` into one folder, for example
   `C:\ProgramData\SunshineVirtualDisplay`. If you downloaded them in a browser, run
   `Get-ChildItem C:\ProgramData\SunshineVirtualDisplay | Unblock-File`.
2. Open the Sunshine web UI (`https://localhost:47990`) and go to **Configuration > General**.
   Under **Command Preparations**, click **Add** and enter:
   - **Do command:**
     `powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "C:\ProgramData\SunshineVirtualDisplay\Connect-VirtualDisplay.ps1"`
   - **Undo command:**
     `powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "C:\ProgramData\SunshineVirtualDisplay\Disconnect-VirtualDisplay.ps1"`
   - Tick **Run as administrator** (`elevated`). The scripts need it to enable and disable the
     driver device and to edit `vdd_settings.xml`. Sunshine starts elevated commands in your
     desktop session without a UAC prompt.
3. Click **Save**, then **Apply** (or restart Sunshine).

The same entry written directly in `sunshine.conf` looks like this:

```ini
global_prep_cmd = [{"do":"powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File \"C:\\ProgramData\\SunshineVirtualDisplay\\Connect-VirtualDisplay.ps1\"","elevated":true,"undo":"powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File \"C:\\ProgramData\\SunshineVirtualDisplay\\Disconnect-VirtualDisplay.ps1\""}]
```

### Script parameters

Add these parameters to the do or undo command line after the script path.

`Connect-VirtualDisplay.ps1`:

| Parameter | Default | Purpose |
| --- | --- | --- |
| `-DisablePhysicalDisplays` | off | Turn off every display except the virtual one while streaming. |
| `-KeepOnePhysicalDisplay` | off | Keep one physical display on (the least demanding one) and turn the others off while streaming. Can't be combined with `-DisablePhysicalDisplays`. See [Physical monitors while streaming](#physical-monitors-while-streaming). |
| `-PhysicalDisplayToKeep <name>` | least demanding | The physical display to keep on: monitor ID (such as `DELA0A3`), device path, friendly name or `\\.\DISPLAYn` name. Implies `-KeepOnePhysicalDisplay`. |
| `-ContinueOnError` | off | After a failed setup (which is rolled back), exit 0 so Sunshine streams the physical display instead of cancelling the launch. |
| `-Scale <percent>` | from `scaling.json` | Use this scale (for example `200`) instead of the rules. |
| `-NoScaling` | off | Leave Windows scaling alone. |
| `-ScalingConfigPath` | `scaling.json` next to the script | Scaling rules file. |
| `-Width`, `-Height`, `-RefreshRate` | from `SUNSHINE_CLIENT_*` | Set the mode by hand, for testing. |
| `-VddSettingsPath` | registry `VDDPATH`, else `C:\VirtualDisplayDriver\vdd_settings.xml` | Driver settings file. |
| `-DeviceHardwareId` | `Root\MttVDD` | How to find the driver's device. |
| `-DeviceFriendlyName` | `Virtual Display Driver`, `IddSampleDriver Device HDR` | Device Manager names to look for, if the hardware ID doesn't match. |
| `-AdapterName` | same as above | Adapter name Windows reports for the virtual display. |
| `-MonitorIdPattern` | `MTT1337` | Text in the virtual monitor's ID (from the driver's built-in EDID). Change it if you use a custom EDID. |
| `-DisplayWaitSeconds` | `20` | How long to wait for the virtual monitor after enabling the driver. |
| `-StateDirectory`, `-LogPath` | under `C:\ProgramData\SunshineVirtualDisplay` | Where the state file and log go. |

`Disconnect-VirtualDisplay.ps1`:

| Parameter | Purpose |
| --- | --- |
| `-KeepDriverEnabled` | Leave the driver's device enabled after restoring the layout. By default it is disabled, which removes the virtual monitor. |
| `-DisableDriver` | Disable the driver's device even when no saved state exists. Use this to recover if the state file was lost. |
| `-DisplayWaitSeconds` | How long to wait for the virtual monitor to leave the desktop after disabling the device (default `10`). |
| `-DesktopAccessWaitSeconds` | How long to retry a layout change that Windows denies with `ERROR_ACCESS_DENIED` (default `30`). Sunshine waits for the undo command to finish. |
| `-DeviceHardwareId`, `-DeviceFriendlyName`, `-AdapterName`, `-MonitorIdPattern`, `-StateDirectory`, `-LogPath` | Same as for the connect script. |

## Testing

Run these from an **elevated** PowerShell window on the host, with Sunshine idle:

```powershell
cd C:\ProgramData\SunshineVirtualDisplay
# Switch to a 2560x1600 mode at 60 Hz (use your client's resolution)
powershell -NoProfile -ExecutionPolicy Bypass -File .\Connect-VirtualDisplay.ps1 -Width 2560 -Height 1600 -RefreshRate 60
# ...the virtual display should now be primary at 2560x1600...
powershell -NoProfile -ExecutionPolicy Bypass -File .\Disconnect-VirtualDisplay.ps1
```

If you run the test from a Remote Desktop session, the result won't match a real stream, because
RDP replaces the console displays. Run it at the machine, or through Sunshine itself.

Then test through Sunshine: connect from Moonlight, start an app, check that the stream fills the
client's screen, quit the app (**Quit App** in Moonlight, not just closing the stream), and check that the
virtual display is gone and the normal monitors come back.

## Troubleshooting

- **Log file:** `C:\ProgramData\SunshineVirtualDisplay\logs\sunshine-vdd.log`. Each run logs the
  Sunshine environment (`Sunshine environment: SUNSHINE_APP_ID=...`), the requested mode, the driver device and its status, the display list before and after each change,
  and the Windows error code of any failed call. The previous log is kept as `sunshine-vdd.log.1`.
  Sunshine's own log (**Troubleshooting** page in the web UI) shows whether the prep command ran and
  what exit code it returned.
- **"Administrator rights are required":** turn on **Run as administrator** for the prep command.
- **"Virtual Display Driver device not found":** the log lists every Display-class device it found.
  Pass the right name or hardware ID with `-DeviceFriendlyName` or `-DeviceHardwareId`.
- **"settings file not found":** pass `-VddSettingsPath` with the full path to `vdd_settings.xml`.
- **"did not appear on the desktop":** open **Settings > System > Display** during a stream. Make
  sure the virtual display isn't set to *Disconnect this display*, then increase
  `-DisplayWaitSeconds`.
- **Mode rejected:** the log lists the modes the virtual monitor offers. Confirm that the mode was
  added to `vdd_settings.xml`. Virtual Driver Control can rewrite that file, so re-add the mode there
  or let the script add it again.
- **Stream shows the wrong screen:** clear Sunshine's `output_name` (capture display) so it captures
  the primary display, and keep `dd_configuration_option` disabled.
- **Text is tiny or huge on the client:** look for `Scale for ...` and `Set \\.\DISPLAYn scale` in the
  log. Add your client's resolution with the percentage you want to `scaling.json` (see
  [Display scaling](#display-scaling)). If the log shows `Could not set display scaling`, the
  undocumented API failed on your Windows build. Set the scale by hand in
  **Settings > System > Display** while streaming and add `-NoScaling` to the do command.
- **The virtual display stays on after the stream:** first check that the app was quit (see
  [Ending the session](#ending-the-session)). Closing the stream without quitting leaves the app
  running, so the undo command doesn't run. In the log, every undo run starts with
  `===== Disconnect-VirtualDisplay start =====`. If that line is missing, Sunshine didn't run
  undo. If it's there, the `Step 2` and `Driver device after disabling` lines show what happened to
  the device. There, `problem=22` means the device is disabled and `problem=14` means Windows
  needs a restart to disable it.
- **`ERROR_ACCESS_DENIED` (error 5) in the log:** Windows refused to change the layout. The
  `Session ..., own desktop=..., input desktop=...` line shows the desktop the script ran on. An
  input desktop other than `Default`, or `not accessible`, means the lock screen or a UAC prompt
  was showing. Unlock the PC, then run `Disconnect-VirtualDisplay.ps1` from an elevated PowerShell
  window. It uses the saved state that the failed run kept.
- **The normal layout didn't come back:** to recover by hand, run
  `Disconnect-VirtualDisplay.ps1 -DisableDriver` from an elevated PowerShell window, or press
  **Win+P** and choose **PC screen only**.
- **The physical monitor stays black:** as a last resort, disable **Virtual Display Driver** in
  **Device Manager > Display adapters** (in Safe Mode if needed) and restart.

## Uninstall

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/install.ps1))) -Uninstall
```

This command:

1. Restores the normal displays if a session is still recorded.
2. Removes only this project's `global_prep_cmd` entry (after backing up `sunshine.conf`) and
   restarts Sunshine.
3. Deletes the scripts and state, but keeps the logs and your `scaling.json`.

Modes added to `vdd_settings.xml` stay in place. The original file is saved next to it as
`vdd_settings.xml.sunshine-backup`.

## Files

| File | Purpose |
| --- | --- |
| `install.ps1` | One-line installer and uninstaller. |
| `scripts/Connect-VirtualDisplay.ps1` | Sunshine do command. |
| `scripts/Disconnect-VirtualDisplay.ps1` | Sunshine undo command. |
| `scripts/SunshineVdd.psm1` | Shared helpers: Windows display API wrappers, driver settings, scaling, logging, and state. |
| `scripts/scaling.json` | Default scaling rules. The installer copies it once and keeps your edits. |
