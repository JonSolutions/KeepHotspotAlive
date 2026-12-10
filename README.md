# KeepHotspotAlive

Keep a Windows laptop's **Mobile Hotspot** running around the clock. Three independent, reversible components, each with its own backup, read-back verification and restore script.

| Component | What it does | Folder |
|---|---|---|
| **Hotspot watchdog** | Scheduled task that restarts the hotspot whenever it turns off; disables the hotspot idle timeout | [`hotspot-watchdog`](hotspot-watchdog) |
| **Wi-Fi power saving** | Stops Windows powering down the Wi-Fi adapter | [`wifi-power`](wifi-power) |
| **Power plan** | Lid close = do nothing; sleep and hibernate = never | [`power-plan`](power-plan) |

Use one or all of them. The watchdog alone fixes most "hotspot turned itself off" cases; the other two remove the usual causes of the laptop or its radio going to sleep.

## Requirements

- Windows 10 or 11 with Mobile Hotspot support and a working upstream connection (Ethernet, Wi-Fi or cellular)
- Administrator rights
- Windows PowerShell 5.1 (`powershell.exe`). Starting a script from PowerShell 7 works: it re-launches itself in 5.1.

## Quick start

Open **PowerShell as Administrator**, then from the repo folder:

```powershell
Set-Location .\hotspot-watchdog
.\Install-KeepHotspotAlive.ps1
```

If scripts are blocked by execution policy, run for the current window only:

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
```

Then optionally:

```powershell
Set-Location ..\wifi-power
.\Set-WifiPowerSaving.ps1 -RestartAdapter

Set-Location ..\power-plan
.\Set-AlwaysOnPower.ps1            # mains power only (default)
```

Watch the watchdog:

```powershell
Get-Content "$env:ProgramData\KeepHotspotAlive\Logs\watchdog.log" -Tail 20 -Wait
```

## Undo everything

```powershell
.\hotspot-watchdog\Uninstall-KeepHotspotAlive.ps1
.\wifi-power\Restore-WifiPowerSaving.ps1 -RestartAdapter
.\power-plan\Restore-AlwaysOnPower.ps1
```

## Where things live

Everything runtime lives in `%ProgramData%\KeepHotspotAlive` (writable by Administrators and SYSTEM only):

| File | Created by |
|---|---|
| `Watchdog.ps1`, `Logs\watchdog.log` | hotspot-watchdog |
| `registry-backup.json` | hotspot-watchdog |
| `wifi-power-backup.json` | wifi-power |
| `power-backup-<scheme-guid>.json` | power-plan |

Backups are taken once and never overwritten on re-run; a restore deletes its backup so the next apply takes a fresh snapshot.

## Security notes

- The watchdog script runs from a folder ordinary users cannot write to, so it cannot be swapped for malicious code.
- The task runs as your normal user with limited rights, not as SYSTEM.
- An always-on hotspot stays exposed. Use WPA2 or WPA3 with a strong passphrase (Settings > Network & internet > Mobile hotspot).
- `-ExecutionPolicy Bypass` is used in the task command line because the script is unsigned. Sign it if you need AllSigned.

## Known limitations

- `PublicConnectionTimeout = 0` is the commonly cited value for "never time out", but Microsoft does not document it. The watchdog covers the gap by restarting the hotspot within about `PollSeconds`. Also turn off Settings > Mobile hotspot > Power saving.
- The registry idle-timeout change may need a reboot.
- On Modern Standby laptops, firmware can sleep the machine regardless of timeouts.
- Scripts were written against Windows PowerShell 5.1 on Windows 11. Test on a non-critical machine first, particularly on managed or corporate devices where group policy may override these settings.

## Development

CI (`.github/workflows/lint.yml`) parses every script and runs PSScriptAnalyzer. Keep scripts ASCII-only (Windows PowerShell 5.1 misreads BOM-less UTF-8).

## License

MIT, see [LICENSE](LICENSE).
