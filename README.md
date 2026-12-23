# sunshine-custom-displays

Sunshine prep commands for Windows that give each Moonlight session its own virtual monitor at the
client's resolution and refresh rate, then restore the host's monitor layout when the session ends.
An HDMI dummy plug can [take the place of the virtual monitor](#streaming-to-a-dummy-plug).

> Not yet tested on real hardware. If something breaks, attach the [log](TROUBLESHOOTING.md#common-problems) to an issue.

## Prerequisites

- Windows 10 or 11 with [Sunshine](https://github.com/LizardByte/Sunshine) installed as a service.
- [Virtual Display Driver](https://github.com/VirtualDrivers/Virtual-Display-Driver/releases/latest),
  listed under **Device Manager > Display adapters**. Not needed with a dummy plug.
- In Sunshine, leave `output_name` unset and `dd_configuration_option = disabled`.

## Quickstart

Run one command in PowerShell on the host. Rerun with a different option to switch modes or update.

```powershell
# Default: keep all physical monitors on
irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/install.ps1 | iex

# Keep one physical monitor on, turn the rest off
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/install.ps1))) -KeepOnePhysicalDisplay

# Turn every physical monitor off (see "If something goes wrong" below); press Esc 3x at the host to get them back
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

Restoring turns on every physical monitor connected at that moment, so one that was plugged in or
woke up during the stream isn't left off. The trade-off: a monitor you keep switched off in Windows,
such as a TV, also comes on after every stream. Only a [dummy plug](#streaming-to-a-dummy-plug) you
stream to stays off.

## Choosing the monitor to keep

`-KeepOnePhysicalDisplay` keeps the monitor with the lowest pixel rate. To pick one, pass
`-PhysicalDisplayToKeep` instead (it implies keep-one mode):

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/install.ps1))) -PhysicalDisplayToKeep DELA0A3
```

Use a monitor ID, friendly name, device path, or display name such as `\\.\DISPLAY2`. Wildcards
work and case is ignored. The log lists candidates under `Active physical displays, least demanding first`.

## Streaming to a dummy plug

`-StreamDisplay` streams to a physical display, such as an HDMI dummy plug, instead of a virtual one.
The display is off whenever no stream is running. Run both commands at the host, not through Remote
Desktop. The first lists the connected monitors, the second takes a monitor ID or name from that list:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/install.ps1))) -ListDisplays

& ([scriptblock]::Create((irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/install.ps1))) -StreamDisplay IDVED11
```

- **On and off:** the installer turns the display off right away. A stream turns it on and makes it
  primary; Quit App, triple-Esc recovery, and a failed start turn it off again. If it is the only monitor
  connected, it stays on, because Windows needs one.
- **Mode:** the display gets the client's resolution and refresh rate, or the closest mode it offers.
  The resolution comes first: with a plug limited to 2560x1440 at 60 Hz, a 3440x1440 client at 120 Hz gets
  that mode, with black bars. The log names the mode. To choose another, add `-Width`, `-Height`, or
  `-RefreshRate` to the do command.
- **Other monitors:** add `-KeepOnePhysicalDisplay`, `-PhysicalDisplayToKeep`, or
  `-DisablePhysicalDisplays` as usual. The streamed display never counts as one of them.
- **Going back:** rerun the installer without `-StreamDisplay`, or uninstall. Either turns the display on
  again as an ordinary monitor.

With a [manual setup](AGENTS.md#manual-setup-and-testing), also copy `Set-StreamDisplay.ps1` and add
`-StreamDisplay IDVED11` to both the do and the undo command. After setting this up, go through the
[dummy plug checklist](TROUBLESHOOTING.md#dummy-plug-checklist).

## If something goes wrong

`-DisablePhysicalDisplays` can leave the host with no local screen if restoring fails. Only use it if
you can reach the host from another device. Press **Esc three times quickly** on the host's keyboard
to bring the screens back.

See [TROUBLESHOOTING.md](TROUBLESHOOTING.md) for logs, recovery steps, and common problems.

## Display scaling

Scaling on the virtual display, or on the dummy plug for the mode it got, follows
`C:\ProgramData\SunshineVirtualDisplay\scaling.json` (kept across updates; see the
[defaults](scripts/scaling.json)). Map exact resolutions in `resolutions`, e.g.
`{ "2560x1600": 150 }`; otherwise the largest matching `minShortSide` rule applies. Set
`"enabled": false` to turn it off, or add `-Scale <percent>` or `-NoScaling` to the do command.

## Mods

Mods are optional scripts that run when a session starts and ends. All are off by default, and each
has its own one-line installer in `mods/<name>/` that sets everything up. A mod with an `apps` list
runs only when you launch one of those apps from Moonlight, using the names shown there. Leave the
list empty to run it for every app. Settings live in `C:\ProgramData\SunshineVirtualDisplay\mods.json`
(kept across updates; edit it as administrator).

- **[`runelite-stretched-mode`](mods/runelite/README.md)** turns on RuneLite's Stretched Mode plugin
  for the session, then puts the previous setting back on Quit App. It adds the `RuneLite` app to
  Sunshine for you:

  ```powershell
  irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/mods/runelite/install.ps1 | iex
  ```

Parameters, uninstall details, and internals are in [AGENTS.md](AGENTS.md).
