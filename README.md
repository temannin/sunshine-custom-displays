# sunshine-custom-displays

Sunshine prep commands for Windows that give each Moonlight session its own virtual monitor at the
client's resolution and refresh rate, then restore the host's monitor layout when the session ends.

> Not yet tested on real hardware. If something breaks, attach the [log](TROUBLESHOOTING.md#common-problems) to an issue.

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

## Choosing the monitor to keep

`-KeepOnePhysicalDisplay` keeps the monitor with the lowest pixel rate. To pick one, pass
`-PhysicalDisplayToKeep` instead (it implies keep-one mode):

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/install.ps1))) -PhysicalDisplayToKeep DELA0A3
```

Use a monitor ID, friendly name, device path, or display name such as `\\.\DISPLAY2`. Wildcards
work and case is ignored. The log lists candidates under `Active physical displays, least demanding first`.

## If something goes wrong

`-DisablePhysicalDisplays` can leave the host with no local screen if restoring fails. Only use it if
you can reach the host from another device. Press **Esc three times quickly** on the host's keyboard
to bring the screens back.

See [TROUBLESHOOTING.md](TROUBLESHOOTING.md) for logs, recovery steps, and common problems.

## Display scaling

Scaling on the virtual display follows `C:\ProgramData\SunshineVirtualDisplay\scaling.json`
(kept across updates; see the [defaults](scripts/scaling.json)). Map exact resolutions in
`resolutions`, e.g. `{ "2560x1600": 150 }`; otherwise the largest matching `minShortSide` rule
applies. Set `"enabled": false` to turn it off, or add `-Scale <percent>` or `-NoScaling` to the
do command.

## Mods

Mods are optional scripts that run when a session starts and ends. All are off by default. Turn one
on by setting `"enabled": true` in `C:\ProgramData\SunshineVirtualDisplay\mods.json` (kept across
updates; edit it as administrator). A mod with an `apps` list runs only when you launch one of those
apps from Moonlight, using the names shown there. Leave the list empty to run it for every app.

- **`runelite-stretched-mode`** turns on RuneLite's Stretched Mode plugin for the session, then puts
  the previous setting back on Quit App. By default it runs only for an app named `RuneLite`.
  RuneLite reads the setting at startup, so a client that is already open needs a restart. It edits
  the active RuneLite profile; set `profile` to a name if your character uses a different one.

  With a Jagex account, add an app named `RuneLite` in Sunshine that starts the Jagex Launcher with
  `--launch=osrs_runelite`. Adjust the path if yours is installed elsewhere:

  ```text
  "C:\Program Files (x86)\Jagex Launcher\JagexLauncher.exe" --launch=osrs_runelite
  ```

Parameters, uninstall details, and internals are in [AGENTS.md](AGENTS.md).
