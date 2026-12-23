# Troubleshooting

See the [README](README.md) for setup and options.

## Recovery if the screens stay dark

`-DisablePhysicalDisplays` can leave the host with no local screen if restoring fails. Only use it if
you can reach the host from another device. To recover:

1. Press **Esc three times quickly** on the host's keyboard (unlock the host first; the lock screen
   blocks it). Keys sent from the Moonlight client don't count.
2. Trigger undo: **Quit App** in Moonlight, or **Troubleshooting > Force Close** in the Sunshine web UI
   (`https://<host-ip>:47990`).
3. In an elevated PowerShell window on the unlocked host desktop, run:

   ```powershell
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:ProgramData\SunshineVirtualDisplay\Disconnect-VirtualDisplay.ps1" -DisableDriver
   ```

   If you stream to a dummy plug, use `-StreamDisplay IDVED11` (your value) instead of `-DisableDriver`.

4. Press **Win+P** and select **PC screen only**.
5. Last resort: disable **Virtual Display Driver** in Device Manager (Safe Mode if needed) and restart.

## Common problems

- **Logs:** `C:\ProgramData\SunshineVirtualDisplay\logs\sunshine-vdd.log` (previous: `.log.1`).
  Sunshine's log is on its web UI **Troubleshooting** page.
- **Wrong screen streamed:** check the Sunshine settings under [Prerequisites](README.md#prerequisites).
- **Virtual display missing or wrong mode:** make sure it isn't set to **Disconnect this display**
  in **Settings > System > Display**; check the log for offered modes and `vdd_settings.xml`.
- **A physical monitor stays off in default mode:** while streaming, select it in
  **Settings > System > Display**, choose **Extend these displays**, and **Keep changes** once.
- **A monitor you keep switched off comes on after a stream:** expected. Restoring turns on every
  connected physical monitor; switch it off again in **Settings > System > Display**, or unplug it.
- **Dummy plug not found:** the log lists the connected monitors after
  `No connected monitor matches -StreamDisplay`. Rerun the installer and pick the plug from its list.
- **Dummy plug has the wrong mode:** look for `Modes \\.\DISPLAY` in the log. It lists every mode the plug
  offers, followed by the one that was set. If the client's resolution is missing,
  [add it](#black-bars-with-a-dummy-plug).
- **Dummy plug on without a stream:** quit the running app. If it stays on, rerun the installer and keep
  the plug as the display to stream.
- **Layout not restored:** look for `===== Disconnect-VirtualDisplay start =====` in the log. On
  `ERROR_ACCESS_DENIED`, unlock the host or dismiss UAC, then follow [Recovery](#recovery-if-the-screens-stay-dark).

## Black bars with a dummy plug

If the plug doesn't offer the client's resolution, the stream uses the closest one and has black bars.
The log then says `does not offer` and names the resolution to add. With an AMD graphics card:

1. With no stream running, turn the plug on from an elevated PowerShell window at the host (use your
   `-StreamDisplay` value):

   ```powershell
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:ProgramData\SunshineVirtualDisplay\Set-StreamDisplay.ps1" -On -Name IDVED11
   ```

2. In AMD Software, search for **Custom** and open **Custom Resolution**. Choose the plug, then
   **Create New**. Enter the resolution and refresh rate from the log, with the timing standard
   **CVT - Reduced Blanking**. The screen may go black briefly.
3. Run the command from step 1 again with `-Off` instead of `-On`, then start the stream.

This worked for an iPad (2360x1640 at 60 Hz) with an RX 9070 XT and an AOC plug. Whether the resolution
survives a restart, and how this works with other graphics cards, is untested. Each client resolution
needs its own entry.

## Dummy plug checklist

Apart from [that stream](#black-bars-with-a-dummy-plug), `-StreamDisplay` has only been tested
against simulated displays. Try these on the host, with
**Settings > System > Display** open:

1. After installing with the plug picked as the display to stream, the dummy plug is off, and it is still off after a restart.
2. Start **Desktop** from Moonlight. The plug is on and primary, the stream shows it, and the resolution
   and scale fit the client. Your monitors are as your chosen mode says.
3. Quit App. The plug is off and your monitors are back in their places, with the right one primary.
4. Repeat with a client whose resolution the plug doesn't offer, such as an ultrawide.
5. With all other monitors set to turn off, press Esc three times at the host. Your monitors come back and the plug
   goes off.
6. Turn your monitor's power off and on again without a stream. The plug is off afterwards.
7. Rerun the installer and pick the virtual display. The plug is on again.

If a step fails, attach the [log](#common-problems) to an issue.
