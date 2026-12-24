# Pointer Speed mod

Changes the Windows pointer speed for a Moonlight session, then puts it back on Quit App. Use it when
the mouse feels slow on a client such as an iPad: Moonlight sends raw mouse movement, so the client's
own tracking speed doesn't apply, and Windows moves the pointer in pixels whatever the display scale is.
It needs the display scripts from the [main install command](../../README.md#quickstart).

## Install

Pick it under **Add or remove mods** in the [main installer](../../README.md#mods), or run this in
PowerShell on the host. Approve the one Windows prompt.

```powershell
irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/mods/pointer-speed/install.ps1 | iex
```

It takes effect the next time you start an app from Moonlight. Sunshine isn't restarted.

To remove it, use the main installer or the script-block form:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/mods/pointer-speed/install.ps1))) -Uninstall
```

## Settings

Set these in `C:\ProgramData\SunshineVirtualDisplay\mods.json` as administrator. Reinstalling keeps them.

- `speed`: 1 to 20, as in Windows' mouse settings. Default 12. 10 is 1x, 12 is 1.5x, 14 is 2x (which
  cancels out 200% scaling), 16 is 2.5x, and 20 is 3.5x.
- `clients`: the Moonlight clients it applies to, by the names they are paired under in Sunshine.
  Default `["iPad"]`; an empty list means every client. The log shows each client's name as
  `SUNSHINE_CLIENT_NAME`.
- `apps`: the Sunshine apps the mod runs for. Default empty, which means every app.

## Notes

- The mouse at the PC has the same speed while the stream runs.
- To find the right speed, move the slider in Windows during a stream, then put that number in `speed`.
  A speed you set yourself during a stream stays after it ends, so set the slider back afterwards.
- It has no effect on input that Moonlight sends as absolute positions, such as direct touch, or on
  games that read raw mouse input.
