# Contributing to sunshine-custom-displays

See the [README](README.md) for installation, streaming modes, and recovery steps.

## Files

| File | Purpose |
| --- | --- |
| [install.ps1](install.ps1) | Installs or removes the scripts and Sunshine global prep-command entry. |
| [scripts/Connect-VirtualDisplay.ps1](scripts/Connect-VirtualDisplay.ps1) | Sunshine do command. Saves the host layout, sets up the virtual display, and applies the selected topology and scale. |
| [scripts/Disconnect-VirtualDisplay.ps1](scripts/Disconnect-VirtualDisplay.ps1) | Sunshine undo command. Removes the virtual display and restores and verifies the saved layout. |
| [scripts/Watch-EscapeRecovery.ps1](scripts/Watch-EscapeRecovery.ps1) | Triple-Esc recovery listener. Connect starts it in the background with `-DisablePhysicalDisplays`; it runs undo when Esc is pressed three times on a local keyboard. |
| [scripts/SunshineVdd.psm1](scripts/SunshineVdd.psm1) | Shared Windows API wrappers, PnP device control, driver XML handling, scaling, logging, and state. |
| [scripts/scaling.json](scripts/scaling.json) | Default scaling rules. The installer copies the file only if it is missing. |
| [scripts/mods.json](scripts/mods.json) | Default mod settings, every mod off. The installer copies the file only if it is missing. |
| [mods/](mods) | Optional mods, one folder each: the mod script, its one-line `install.ps1`, and a README. |
| [mods/catalog.json](mods/catalog.json) | The mods that the main installer lists and can add or remove. |

## Compatibility

- Keep the scripts compatible with Windows PowerShell 5.1. Sunshine's installed prep commands
  use `powershell.exe`. Keep the module's inline `Add-Type` source compatible with C# 5.
- Resolve defaults that depend on `$PSScriptRoot` after `param()`, as both prep scripts do.
- Keep the installer runnable through `irm | iex` and a downloaded script block. Both can
  run without a script file on disk. When elevation needs a new process and there is no file to
  relaunch, the installer downloads itself again. Avoid `exit` in the installer because
  `iex` runs in the caller's shell.
- Treat behavior on real display hardware as untested unless a hardware test is documented.

## How the scripts work

- Sunshine runs the do command at app launch and the undo command when the app session ends.
  Connect reads `SUNSHINE_CLIENT_WIDTH`, `SUNSHINE_CLIENT_HEIGHT`, and `SUNSHINE_CLIENT_FPS`
  unless explicit mode parameters are supplied. Both commands log known `SUNSHINE_*` variables
  (including unset ones) and any additional matching variables from the environment.
- Connect snapshots the active `QueryDisplayConfig` paths and modes, monitor device paths, and
  the driver's enabled state in `%ProgramData%\SunshineVirtualDisplay\state\state.json`. It
  preserves an existing snapshot if a prior undo did not finish. It also records deactivated
  monitor paths and the previous virtual display scale when applicable.
- The module finds the driver by PnP hardware ID or friendly name. Driver settings resolve from `-VddSettingsPath`, the folder named by the `VDDPATH`
  value under
  `HKLM:\SOFTWARE\MikeTheTech\VirtualDisplayDriver`, then `C:\VirtualDisplayDriver`.
  The script adds missing modes to `vdd_settings.xml` and restarts an already-enabled device
  when the XML changes so the driver reloads it.
- Connect sets the mode with `ChangeDisplaySettingsEx`. It rounds client FPS for the Windows mode
  call and tries the driver's default refresh rate if the specific mode is rejected.
  `SetDisplayConfig` repositions the desktop to make the virtual display primary. The opt-in
  physical-display modes use the same API to deactivate paths. Keep-one mode sorts candidates by
  pixel rate, then by monitor device path.
- In default mode, `Get-VddSavedLayoutMatch` identifies the previously active physical monitors
  that are still connected. If any are off, `Set-VddStreamLayout` combines their saved modes and
  relative positions with the current virtual path. It places the virtual display to the right of
  the rightmost physical display, aligns their top edges, and shifts the layout so that the virtual
  display is primary at `(0,0)`. Connect logs a warning if a physical monitor remains off and
  continues the stream.
- The mode change skips `CDS_UPDATEREGISTRY`, and the `SetDisplayConfig` stream layout changes skip
  `SDC_SAVE_TO_DATABASE`. The legacy `ChangeDisplaySettingsEx` primary-display fallback still
  writes the layout because it needs `CDS_UPDATEREGISTRY` with `CDS_NORESET`. Restoring a saved
  layout also writes it to the database.
- Per-monitor scaling uses the undocumented `DisplayConfigGetDeviceInfo` and
  `DisplayConfigSetDeviceInfo` types `-3` and `-4` with layouts from
  [SetDPI](https://github.com/imniko/SetDPI). Scaling failures are logged and the scripts
  continue.
- Connect attempts rollback if setup fails after changes begin. Undo restores scale before removing
  the virtual display. It normally disables the device before restoring topology, remaps the
  saved adapter and target IDs by monitor device path, and skips disconnected targets. If the
  saved layout cannot be applied, it tries Windows' remembered layout, then extend topology.
  Undo verifies the primary display and any still-connected monitors recorded as deactivated.
  Failed undo keeps the state for a retry, and successful undo removes it.
- With `-DisablePhysicalDisplays`, connect stops any recorded triple-Esc listener before it
  changes the displays and, after a successful setup, starts `Watch-EscapeRecovery.ps1` as a
  windowless PowerShell process (`Start-VddEscapeListener`). Sunshine launches prep commands with
  `CREATE_BREAKAWAY_FROM_JOB` and waits only for the prep process itself, so the listener outlives
  the do command without delaying the stream. The listener is recorded in
  `state\esc-listener.json`: its PID, its process start time (so a reused PID is never stopped),
  and the `-EncodedCommand` that started it. A `Local\` mutex keeps it to one per Windows session.
  Undo stops the recorded listener first (`Stop-VddEscapeListener`) and, if the restore then
  fails with the state kept, starts the same command again. Starting or stopping the listener
  never fails connect or undo; problems are logged as warnings.
- The listener registers for keyboard Raw Input with `RIDEV_INPUTSINK` on a hidden window owned
  by a background thread (`SunshineVdd.EscWatch`, inline C#), so a slow PowerShell loop never
  delays keyboard input and Esc is never swallowed. It starts listening before it lists the
  keyboards. Input injected with `SendInput` (Sunshine's Win32 input path, keyboard-sharing and
  remote-control tools) has `hDevice == 0` and is ignored. Sunshine's libvirtualhid keyboard is a
  real Raw Input device, so the listener walks each device's PnP parents with cfgmgr32
  (`CM_Get_Parent`, cached per device) when it lists the keyboards or first gets input from one.
  A device below a `ROOT\` or `SWD\` device other than `ROOT\ACPI_HAL` is treated as software and
  ignored; anything else, including a device that can't be resolved, counts as local. Presses are
  counted per physical device, the first parent that is neither a `HID\` collection nor a USB
  interface (`&MI_xx`), so all collections of one keyboard share a count. Esc is VKey `0x1B` or
  scan code `0x01` without `E0`/`E1`. Auto-repeat (a make without a break within 1.1 s of the
  previous one) and a second press within 50 ms (a sibling collection reporting it again, or
  switch bounce) are not counted. Any other key press on the same physical device resets the
  count; key releases and reports with no key (scan code `0`/`0xFF` or VKey `0`/`0xFF`) don't.
- On a triple press, the listener stops its input thread, removes its own record (so undo doesn't
  stop it), and runs `Disconnect-VirtualDisplay.ps1` in a child process with the connect
  command's device and monitor parameters. On success it exits. If the state is kept, it writes
  its record again and listens for a retry. It exits by itself when `state.json` is missing on two
  checks in a row (writes replace the file, so it can be briefly absent) or names another session,
  when its record is missing twice or names another PID, and after `-MaxHours` (default 24).
- Triple-Esc behavior and limits for users: three presses of Esc within `-EscapeWindowSeconds`
  (default 1.5) on one local keyboard, with no other key on that keyboard in between; holding Esc
  doesn't count, and Esc still reaches the foreground app, so three quick presses in an app do
  trigger a restore mid-stream. Windows delivers no keyboard input to the listener while the lock
  screen, sign-in screen, or a UAC prompt is showing. Keyboards forwarded with `SendInput`
  (Synergy, Barrier, Input Leap, Mouse without Borders, remote-control tools) and Remote Desktop
  don't count. A failed restore leaves the listener running for a retry. Every step is logged
  with the prefix `Esc listener:`, including each keyboard found and how it was classified and up
  to 500 Esc events (device, codes and the counting decision). Other key events are only counted
  per keyboard, in a line every 30 s, before a restore, and at stop. With `-EscapeRecoveryDebug`
  the first 50 key events of every kind are logged one by one too (text keys without codes). The
  stop line reports how many key events arrived and how many presses were counted and ignored.
- Both scripts log to `%ProgramData%\SunshineVirtualDisplay\logs\sunshine-vdd.log` by default.
  Logs include the display inventory, device status, desktop access, and Windows errors.
  Connect records `Displays after the virtual display appeared` and
  `Windows display database layout for the connected monitors`. The latter comes from
  `Write-VddDatabaseLayout`, which uses `Ccd.QueryDatabase` to read the remembered topology
  via `QueryDisplayConfig(QDC_DATABASE_CURRENT)`. In default mode, look for
  `Physical display ...: before ...; after ...` to check individual monitors.
  At startup the module rotates a log larger than 1 MB to `sunshine-vdd.log.1`.

## Mods

- `Invoke-VddMods` runs `mods\<name>.ps1` for each entry in `mods.json` with `"enabled": true`
  whose `apps` list is empty or contains `SUNSHINE_APP_NAME` (case is ignored), at
  the end of connect (after a successful setup) and of undo (even if the restore failed). Keep
  every mod disabled in the committed `mods.json`.
- A mod takes `-Phase Connect|Disconnect`, `-Settings` (its `mods.json` entry) and `-StatePath`, a
  file for what it needs to undo. Undo also runs disabled mods whose state file exists, so a mod
  must delete that file once undone. `SUNSHINE_*` variables are available. Output goes to the log.
- Mods run elevated and Sunshine waits for them, so they must be quick. Errors are logged and never
  fail connect or undo.
- A bundled mod lives in `mods/<name>/` with its own `install.ps1`, which downloads the script into
  the install directory's `mods` folder and turns the mod on in `mods.json`; the main `install.ps1`
  doesn't ship mods. Existing installs keep their `mods.json`, so a mod's installer adds the entry
  when it is missing and changes only that mod's `enabled` flag.
- `runelite-stretched-mode` sets `runelite.stretchedmodeplugin` in
  `%USERPROFILE%\.runelite\profiles2\<name>-<id>.properties`. It holds RuneLite's own `.lck` file
  lock while writing, because RuneLite may be saving on exit during undo.
- `pointer-speed` sets the pointer speed with `SPI_SETMOUSESPEED` without saving it to the user's
  settings, and only for the names in its `clients` list (`SUNSHINE_CLIENT_NAME`; empty means every
  client). Undo leaves the speed alone if it is no longer the one the mod set.
- `smooth-scroll` starts a hidden helper (`-Phase Run`, recorded in its state file by PID and start time;
  undo stops it) that replays wheel notches as smooth movement: in `touchpadApps` as two-finger swipes with
  `CreateSyntheticPointerDevice2` (`PT_TOUCHPAD`, Windows 11), elsewhere as small `SendInput` wheel steps.
  Swipes in an app that gets them as wheel messages hung inside Windows while the hook held events back. A
  `WH_MOUSE_LL` hook holds the notches back and Raw Input tells a device's notches from the swipes' own
  wheel events, which have no device. Injecting can wait for the hook, so the hook only queues work and
  never takes a lock. `ScrollMotion` holds the motion logic without any Windows calls; test it with
  `tests/SmoothScroll.Tests.ps1`. The helper logs to `state\mods\smooth-scroll.log`.
- `app-variants` copies every app in Sunshine's `apps.json` to a version with `exclude-global-prep-cmd` and
  the global commands as its own `prep-cmd`, with other monitor flags. It syncs on undo and never restarts
  Sunshine then, which reads its apps only at startup or when its web page saves one.
  `mods\app-variants.json` lists the versions it made; only those are changed or removed. Keep it free of
  background helpers and encoded commands: Microsoft Defender flagged the command that created an earlier
  draft with both. Test it with `tests/AppVariants.Tests.ps1`.
- At an interactive console, `install.ps1` downloads `mods/catalog.json` from its own `-Repository` and
  `-Ref` (`Read-Mods`), and runs the chosen mod's `install.ps1` from there as a script block, with
  `-Uninstall` to remove it. A mod is installed when `mods\<name>.ps1` exists in the install directory,
  and on when `mods.json` also enables it. Mods run elevated, so never list or accept one from another
  repository. A catalog that can't be read only leaves out its mods and adding new ones.
- The mods section can also add the user's own script (`Add-CustomMod`), only from a local file and after
  a warning that defaults to No. It copies the file to `mods\<name>.ps1` and sets `"custom": true` in its
  `mods.json` entry. Only marked entries are listed as custom; scripts put there by hand are left alone.
  Removing one deletes the copy and the mark and keeps its other settings.
- Run `tests/Mods.Tests.ps1` in Windows PowerShell 5.1 to test mods against temporary files.
- Run `tests/RuneLiteInstaller.Tests.ps1` in Windows PowerShell 5.1 to test the RuneLite installer's
  `apps.json` and `mods.json` edits. It loads functions out of `mods/runelite/install.ps1` by name.

### Adding a mod to the catalog

Open a pull request that:

1. Adds `mods/<folder>/` with `<name>.ps1`, `README.md`, and `install.ps1`. `mods/runelite/` is the example.
2. Lets `install.ps1` add and, with `-Uninstall`, remove everything the mod needs. It has to take
   `-InstallDirectory`, `-SunshineConfigPath`, `-ServiceName`, `-NoServiceRestart`, `-Ref`, and
   `-Repository`, and must not use `exit`, which would close the main installer.
3. Adds an entry to `mods/catalog.json`: `name` (the script's name and its key in `mods.json`), `folder`,
   `title`, and a `description` of at most 100 characters.

The main installer needs no change. `tests/ModCatalog.Tests.ps1` checks these rules.

## Installer parameters

Use the [installer's script-block form](README.md#installing-with-options) to pass options to a downloaded
copy. The installer identifies its own `global_prep_cmd` entries by the connect and disconnect script
names, preserves other entries, and backs up an existing config before modifying it as
`sunshine.conf.bak-YYYYMMDD-HHMMSS`.
It restarts Sunshine when the prep-command entry changes and sets **Run as administrator**.
`-Uninstall` attempts to restore a recorded session, removes the entry, and deletes the installed
scripts and state. It keeps logs, `scaling.json`, `mods.json`, installed mods (remove them with their own
installers), user-added mods, and modes added to `vdd_settings.xml`; the scripts
save the original as `vdd_settings.xml.sunshine-backup` the first time they modify it.
Scaling rounds to the nearest step Windows allows for the monitor.

| Parameter | Purpose |
| --- | --- |
| `-DisablePhysicalDisplays` | Switch off the other displays during the stream. Mutually exclusive with both keep-one options. |
| `-KeepOnePhysicalDisplay` | Keep one active physical monitor on during the stream. |
| `-PhysicalDisplayToKeep <name>` | Choose the physical monitor to keep. Implies `-KeepOnePhysicalDisplay`. |
| `-SunshineConfigPath <path>` | Override config discovery. The installer checks the service install location and then `%ProgramFiles%\Sunshine\config\sunshine.conf`. |
| `-ServiceName <name>` | Override the Windows service used for config discovery and restart. Default `SunshineService`. |
| `-Ref <branch/tag/commit>` | Select the download ref. Default `main`. |
| `-Repository <owner/repo>` | Select the download repository. Default `temannin/sunshine-custom-displays`. |
| `-InstallDirectory <path>` | Override the script directory. Default `%ProgramData%\SunshineVirtualDisplay`. The prep scripts' default state and log paths are independent of this setting. |
| `-NoServiceRestart` | Skip restarting or starting Sunshine. |
| `-Uninstall` | Remove the prep-command entry and installed scripts. |

## Prep-command parameters

Add parameters after the script path in Sunshine's do or undo command.

| Connect parameter | Purpose |
| --- | --- |
| `-DisablePhysicalDisplays`, `-KeepOnePhysicalDisplay`, `-PhysicalDisplayToKeep <name>` | Select the physical-display behavior, as with the installer. |
| `-Width`, `-Height`, `-RefreshRate` | Override individual values from the Sunshine client environment. |
| `-VddSettingsPath <path>` | Override driver XML discovery. |
| `-ContinueOnError` | Return exit code 0 after a setup failure so Sunshine can proceed. The default is exit code 1. |
| `-Scale <percent>`, `-NoScaling` | Set an explicit scale or skip scaling entirely. |
| `-ScalingConfigPath <path>` | Override the settings file. Default `scaling.json` beside the connect script. |
| `-NoEscapeRecovery` | With `-DisablePhysicalDisplays`, don't start the triple-Esc recovery listener. |
| `-EscapeWindowSeconds <seconds>` | With `-DisablePhysicalDisplays`, the time allowed for the three Esc presses. Default 1.5, range 0.3 to 10. |
| `-EscapeRecoveryDebug` | With `-DisablePhysicalDisplays`, the listener also logs the first 50 key events of every kind, not only Esc events. |

| Disconnect parameter | Purpose |
| --- | --- |
| `-KeepDriverEnabled` | Leave the driver enabled while restoring the layout, for example on a headless host. |
| `-DisableDriver` | Remove the virtual display and try Windows' remembered layout even when the state file is missing. |
| `-DesktopAccessWaitSeconds <seconds>` | Retry `SetDisplayConfig` when Windows returns `ERROR_ACCESS_DENIED`. Default 30 seconds. |

| Shared parameter | Default |
| --- | --- |
| `-DeviceHardwareId` | `Root\MttVDD` |
| `-DeviceFriendlyName`, `-AdapterName` | `Virtual Display Driver` and `IddSampleDriver Device HDR` |
| `-MonitorIdPattern` | `MTT1337`, which comes from the driver's default EDID. |
| `-DisplayWaitSeconds` | 20 seconds to appear on connect, 10 seconds to disappear on undo. |
| `-StateDirectory` | `%ProgramData%\SunshineVirtualDisplay\state` |
| `-LogPath` | `%ProgramData%\SunshineVirtualDisplay\logs\sunshine-vdd.log` |

## Manual setup and testing

For manual setup, copy both prep scripts, `Watch-EscapeRecovery.ps1`, the module,
`scaling.json`, `mods.json`, and the `mods` folder into one directory.
If you downloaded the files in a browser, run
`Get-ChildItem C:\ProgramData\SunshineVirtualDisplay | Unblock-File` with the directory you
used. Add the following commands as the do and undo fields in Sunshine under
**Configuration > General > Command Preparations**. Enable **Run as administrator**, then save and
apply the configuration.

```powershell
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "C:\ProgramData\SunshineVirtualDisplay\Connect-VirtualDisplay.ps1"
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "C:\ProgramData\SunshineVirtualDisplay\Disconnect-VirtualDisplay.ps1"
```

To exercise the scripts directly, run these commands in an elevated PowerShell window on the host
with Sunshine idle. Use the console desktop because Remote Desktop uses a different display layout.

```powershell
Set-Location C:\ProgramData\SunshineVirtualDisplay
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Connect-VirtualDisplay.ps1 -Width 2560 -Height 1600 -RefreshRate 60
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Disconnect-VirtualDisplay.ps1
```

Check that the virtual display is primary at 2560×1600 after connect and that the previous layout
returns after undo. Repeat through Sunshine using Moonlight's **Quit App** to trigger undo.
