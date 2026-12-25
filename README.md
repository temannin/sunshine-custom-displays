# sunshine-custom-displays

Sunshine prep commands for Windows that give each Moonlight session its own virtual monitor at the
client's resolution and refresh rate, then restore the host's monitor layout when the session ends.
An HDMI dummy plug can [take the place of the virtual monitor](#streaming-to-a-dummy-plug).

> Barely tested on real hardware ([one dummy plug stream](TROUBLESHOOTING.md#black-bars-with-a-dummy-plug)). If something breaks, attach the [log](TROUBLESHOOTING.md#common-problems) to an issue.

## Prerequisites

- Windows 10 or 11 with [Sunshine](https://github.com/LizardByte/Sunshine) installed as a service.
- [Virtual Display Driver](https://github.com/VirtualDrivers/Virtual-Display-Driver/releases/latest),
  listed under **Device Manager > Display adapters**. Not needed with a dummy plug.
- In Sunshine, leave `output_name` unset and `dd_configuration_option = disabled`.

## Quickstart

Run one command in PowerShell at the host:

```powershell
irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/install.ps1 | iex
```

It asks what you want: a virtual display or a connected monitor such as a dummy plug to stream, and
whether the other monitors stay on, all turn off, or one stays on. Press Enter to take the default.
Run it again to change the settings, add or remove [mods](#mods), update, or uninstall (quit the
running app first).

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

## Streaming to a dummy plug

Pick the plug when the installer asks what to stream. Run it at the host, not through Remote Desktop.

- **On and off:** the installer turns the display off right away. A stream turns it on and makes it
  primary; Quit App, triple-Esc recovery, and a failed start turn it off again. If it is the only monitor
  connected, it stays on, because Windows needs one.
- **Mode:** the display gets the client's resolution and refresh rate, or the closest mode it offers.
  The resolution comes first: with a plug limited to 2560x1440 at 60 Hz, a 3440x1440 client at 120 Hz gets
  that mode, with black bars. The log names the mode and the resolution to
  [add to the plug](TROUBLESHOOTING.md#black-bars-with-a-dummy-plug) for an exact fit.
  To choose another, add `-Width`, `-Height`, or `-RefreshRate` to the do command.
- **Going back:** run the installer again and pick the virtual display, or uninstall. Either turns the
  display on again as an ordinary monitor.

After setting this up, go through the [dummy plug checklist](TROUBLESHOOTING.md#dummy-plug-checklist).

## Installing with options

For scripts, pass the choices as options; the installer then asks nothing:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/install.ps1))) -StreamDisplay IDVED11 -KeepOnePhysicalDisplay
```

| Option | Effect |
| --- | --- |
| `-ListDisplays` | Only list the connected monitors, to find the `-StreamDisplay` value. Installs nothing. |
| `-StreamDisplay <id or name>` | Stream this monitor instead of a virtual display. Without it, the virtual display is used. |
| `-KeepOnePhysicalDisplay` | Keep the monitor with the lowest pixel rate on and turn the rest off. |
| `-PhysicalDisplayToKeep <name>` | Keep this monitor on: monitor ID, friendly name, device path, or display name such as `\\.\DISPLAY2`. Wildcards work. |
| `-DisablePhysicalDisplays` | Turn every other monitor off (see "If something goes wrong" below). |
| `-Uninstall` | Remove the setup. |

With no other monitor option, all monitors stay on. The streamed monitor never counts as one of them.
The log lists candidates to keep under `Active physical displays, least demanding first`. With a
[manual setup](AGENTS.md#manual-setup-and-testing), also copy `Set-StreamDisplay.ps1` and add
`-StreamDisplay IDVED11` to both the do and the undo command.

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

Mods are optional scripts that run when a session starts and ends. All are off by default. The
[installer](#quickstart) lists them after the setup, and under **Add or remove mods** when you run it
again. Pick one to set it up, turn it on, reinstall it, or remove it. The list has only mods reviewed and
merged into this repository; to offer yours, [open a pull request](AGENTS.md#adding-a-mod-to-the-catalog).
You can also use [your own script](#your-own-mods) without that.

Each mod also has its own one-line installer in `mods/<name>/`. A mod with an `apps` list
runs only when you launch one of those apps from Moonlight, using the names shown there. Leave the
list empty to run it for every app. Settings live in `C:\ProgramData\SunshineVirtualDisplay\mods.json`
(kept across updates; edit it as administrator).

- **[`runelite-stretched-mode`](mods/runelite/README.md)** turns on RuneLite's Stretched Mode plugin
  for the session, then puts the previous setting back on Quit App. It adds the `RuneLite` app to
  Sunshine for you:

  ```powershell
  irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/mods/runelite/install.ps1 | iex
  ```

- **[`pointer-speed`](mods/pointer-speed/README.md)** raises the Windows pointer speed while a client
  named `iPad` is streaming, then puts it back on Quit App. The speed and the client names are settings:

  ```powershell
  irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/mods/pointer-speed/install.ps1 | iex
  ```

- **[`smooth-scroll`](mods/smooth-scroll/README.md)** makes trackpad scrolling from a client named `iPad`
  glide and bounce much as it does on iPadOS, in the `Desktop` app. It needs Windows 11:

  ```powershell
  irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/mods/smooth-scroll/install.ps1 | iex
  ```

- **[`app-variants`](mods/app-variants/README.md)** keeps a second version of every Sunshine app that leaves
  the monitors on, such as `Desktop (monitors on)`, in sync with the original. Run this one in PowerShell as
  administrator:

  ```powershell
  irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/mods/app-variants/install.ps1 | iex
  ```

### Your own mods

> **At your own risk.** Your own mods run as administrator every time a stream starts and ends. They are
> not reviewed or supported by this project, which takes no responsibility for what they do. Only add a
> script you wrote or have read and trust.

In the installer's list of mods, choose **Add your own mod** and give the full path of a `.ps1` file on
the PC. Its name can have letters, digits, `-` and `_`, and must differ from the other mods. The
installer copies it, turns it on, and lists it as `custom`, so you can turn it off or remove it there. To
use a changed script, remove the mod and add it again; its settings are kept.

Sunshine runs the script with Windows PowerShell 5.1 and waits for it, so keep it quick:

```powershell
param([string]$Phase, $Settings, [string]$StatePath)
if ($Phase -eq 'Connect') {
    # A stream started. Save what you change, unless the last session was never undone.
    if (-not (Test-Path -LiteralPath $StatePath)) { 'old value' | Set-Content -LiteralPath $StatePath }
} elseif (Test-Path -LiteralPath $StatePath) {
    # The session ended ($Phase is Disconnect). Put it back, then delete the file.
    Remove-Item -LiteralPath $StatePath
}
```

- `$Settings` is the mod's entry in `mods.json`. Add settings of your own there, or app names to `apps`.
  PowerShell's strict mode is on, so reading a setting that isn't there is an error.
- `$StatePath` is a file for the mod to use. While it exists, the mod also runs at the end of a session
  when it is off, so delete it once everything is put back.
- `SUNSHINE_*` environment variables such as `SUNSHINE_APP_NAME` are available. Output and errors go to
  the [log](TROUBLESHOOTING.md#common-problems); an error never stops the stream.

Parameters, uninstall details, and internals are in [AGENTS.md](AGENTS.md).
