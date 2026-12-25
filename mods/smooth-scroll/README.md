# Smooth Scrolling mod

Makes scrolling with a trackpad on an iPad feel closer to iPadOS during a Moonlight session: pages follow
the fingers smoothly, glide on after a flick, and bounce at the end where the app supports it. It needs
Windows 11 and the display scripts from the [main install command](../../README.md#quickstart).

Without it, scrolling stops dead: Moonlight doesn't send the glide that iPadOS adds after the fingers lift.
Where Sunshine uses its virtual HID mouse, it also rounds the rest to whole wheel notches. While the
stream runs, this mod plays the scrolling back as smooth movement: in browsers as two-finger swipes on a
virtual Windows touchpad, and in other apps as a fine-grained mouse wheel.

## Install

Pick it under **Add or remove mods** in the [main installer](../../README.md#mods), or run this in
PowerShell on the host. Approve the one Windows prompt.

```powershell
irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/mods/smooth-scroll/install.ps1 | iex
```

It takes effect the next time you start an app from Moonlight. Sunshine isn't restarted.

To remove it, use the main installer or the script-block form:

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/temannin/sunshine-custom-displays/main/mods/smooth-scroll/install.ps1))) -Uninstall
```

## The bounce

Edge bounces at the top and bottom of a page by default. In Chrome, open `chrome://flags`, set **Elastic
Overscroll** to **Enabled**, and restart it. Other apps glide but don't bounce.

## Settings

Set these in `C:\ProgramData\SunshineVirtualDisplay\mods.json` as administrator. Reinstalling keeps them.

- `speed`: how far a swipe scrolls, 0.25 to 4. Default 1, which is meant to match iPadOS.
- `glide`: how long a flick keeps going, 0 to 3. Default 1.6. 0 leaves only Windows' own short glide. A page
  that reaches its end springs back once the glide is over, up to about 1.5 s after a hard flick; a lower value bounces back
  sooner.
- `touchpadApps`: the programs, without `.exe`, that get touchpad swipes. Default `["msedge", "chrome"]`.
  Be careful with adding others: swipes made an app that treats them as a mouse wheel hang in testing.
- `clients`: the Moonlight clients it applies to, by the names they are paired under in Sunshine.
  Default `["iPad"]`; an empty list means every client.
- `apps`: the Sunshine apps the mod runs for. Default `["Desktop"]`. Leave games out: they expect a
  plain mouse wheel.

## Notes

- A wheel on a mouse at the PC glides too while the stream runs.
- Scrolling with Ctrl, Shift or Alt held is left as it is. A click stops a glide.
- Moonlight doesn't say when the fingers lift, so the mod takes a short gap in a quick swipe as the end.
- The helper's log is `C:\ProgramData\SunshineVirtualDisplay\state\mods\smooth-scroll.log`.
