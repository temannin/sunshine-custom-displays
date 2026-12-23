# RuneLite Stretched Mode mod

Turns on RuneLite's Stretched Mode plugin for a Moonlight session, so the game fills the virtual
display at the client's resolution, then puts the previous setting back on Quit App. It needs the
display scripts from the [main install command](../../README.md#quickstart).

## Install

Pick it under **Add or remove mods** in the [main installer](../../README.md#mods), or run this in
PowerShell on the host. Approve the one Windows prompt.

```powershell
irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/mods/runelite/install.ps1 | iex
```

Either way, its installer:

- downloads the mod script to `C:\ProgramData\SunshineVirtualDisplay\mods`,
- turns the mod on in `mods.json` (only its `enabled` flag; the rest of your settings are kept),
- adds an app named `RuneLite` to Sunshine's `apps.json` that starts the Jagex Launcher with
  `--launch=osrs_runelite`, and
- restarts Sunshine only if `apps.json` changed.

Then start the **RuneLite** app from Moonlight and end the session with **Quit App**. RuneLite reads
the setting at startup, so a client that is already open needs a restart.

`apps.json` is backed up as `apps.json.bak-<time>` before any change, your other apps are left as
they are, and rerunning updates the app instead of adding another. The installer finds the Jagex
Launcher on its own. If it can't, it says so and uses
`C:\Program Files (x86)\Jagex Launcher\JagexLauncher.exe`.

Pass options through the script-block form:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/mods/runelite/install.ps1))) -JagexLauncherPath 'D:\Jagex Launcher\JagexLauncher.exe'
```

| Option | Purpose |
| --- | --- |
| `-JagexLauncherPath <path>` | Use this `JagexLauncher.exe` instead of the detected one. |
| `-SunshineAppsPath <path>` | Use this `apps.json`. Default: the `file_apps` setting in `sunshine.conf`, else `apps.json` beside it. |
| `-SunshineConfigPath <path>`, `-ServiceName <name>` | Where to find Sunshine, as for the main installer. |
| `-NoServiceRestart` | Don't restart Sunshine; restart it yourself to see the app. |
| `-InstallDirectory <path>` | Where the main installer put the scripts. Default `%ProgramData%\SunshineVirtualDisplay`. |
| `-Uninstall` | Remove the `RuneLite` app this installer added, turn the mod off, and delete the mod script. |

## Settings

Set these in `C:\ProgramData\SunshineVirtualDisplay\mods.json` as administrator. The installer never
changes them.

- `apps`: the Sunshine apps the mod runs for. Default `["RuneLite"]`; an empty list means every app.
- `profile`: the RuneLite profile to edit. Empty means the active profile. Started from the Jagex
  Launcher, RuneLite prefers a profile set as the character's default over the active one. Set
  `profile` to that name if the log warns about it.
- `runeliteDirectory`: empty means `%USERPROFILE%\.runelite`.

## By hand

Set `"enabled": true` for `runelite-stretched-mode` in `mods.json`, then add an app in Sunshine's web
UI named `RuneLite` with **Command** empty and this line under **Detached Commands** (adjust the path
if yours differs):

```text
"C:\Program Files (x86)\Jagex Launcher\JagexLauncher.exe" --launch=osrs_runelite
```

It has to be a detached command. As the Command, Sunshine ends the session as soon as the launcher
exits.
