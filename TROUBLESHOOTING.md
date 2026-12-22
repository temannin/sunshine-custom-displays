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
- **Layout not restored:** look for `===== Disconnect-VirtualDisplay start =====` in the log. On
  `ERROR_ACCESS_DENIED`, unlock the host or dismiss UAC, then follow [Recovery](#recovery-if-the-screens-stay-dark).

