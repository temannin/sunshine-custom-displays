# App Versions mod

Keeps a second version of every Sunshine app that treats your monitors differently. With `Desktop` and
`RuneLite` in Sunshine, you also get `Desktop (monitors on)` and `RuneLite (monitors on)` in Moonlight, and
choose there whether the monitors go off. It needs the display scripts from the
[main install command](../../README.md#quickstart), set up to switch the monitors off.

## Install

Pick it under **Add or remove mods** in the [main installer](../../README.md#mods), or run this in a
PowerShell window opened with **Run as administrator**. Sunshine restarts, which ends an open stream.

```powershell
irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/mods/app-variants/install.ps1 | iex
```

To remove it and the versions it made, use the main installer.

## How it keeps up

Each time a session ends with **Quit App**, the mod adds versions for new apps, copies changes from the
originals, and removes the versions of apps you deleted. Sunshine reads its apps when it starts, so
**restart Sunshine or the PC** to see the change in Moonlight.

- Change the original, not the version: the next sync overwrites the version.
- Your own apps are never changed. An app that already skips the global prep commands gets no versions.
- A mod that is limited to an app, such as `runelite-stretched-mode`, is also turned on for its new versions.
- `apps.json` and `mods.json` are backed up as `<file>.bak-<time>` before each change.

## Settings

Set these in `C:\ProgramData\SunshineVirtualDisplay\mods.json` as administrator. Reinstalling keeps them.

- `variants`: the versions to keep. Each has a `suffix` for the name and `monitors`: `on`, `one` (keeps the
  least demanding monitor on) or `off`. Default: `[{ "suffix": "(monitors on)", "monitors": "on" }]`. One that
  matches what your apps already do is skipped.
- `exclude`: names of apps that get no other versions. Default empty.
- `apps`: leave this empty, so that the mod runs after every session.
