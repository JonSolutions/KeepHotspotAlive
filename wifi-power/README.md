# Wi-Fi power saving

Stops Windows from powering down the Wi-Fi adapter. Pair it with the hotspot watchdog, or use it alone.

## Apply

Administrator PowerShell, in this folder:

```powershell
.\Set-WifiPowerSaving.ps1 -RestartAdapter
```

| Parameter | Meaning |
|---|---|
| `-AdapterName` | Optional wildcard filter, for example `'Wi-Fi*'`. Default: every physical 802.11 adapter |
| `-RestartAdapter` | Restart the adapter(s) so the driver change applies now. The hotspot drops for about a minute and the watchdog brings it back |

Exit codes: `0` success, `1` failure.

## What it changes

Per physical Wi-Fi adapter (found by media type, not by name):

- Driver `PnPCapabilities = 24`, which clears "Allow the computer to turn off this device to save power"
- `SelectiveSuspend` and `DeviceSleepOnDisconnect` set to Disabled where the driver supports them

For the active power scheme:

- Wireless Adapter Settings > Power Saving Mode = Maximum Performance (`0`) on AC and battery

Original values go to `%ProgramData%\KeepHotspotAlive\wifi-power-backup.json` on the first run. Every change is read back, and the script fails loudly if a value did not stick.

## Restore

```powershell
.\Restore-WifiPowerSaving.ps1 -RestartAdapter
```

Restores the driver value, adapter power features and the power saving index for the saved schemes, verifies, then deletes the backup. It also reads the older backup format (`powercfg-before.txt`) written by earlier versions of this tool.

## Notes

- `SelectiveSuspend: Unsupported` in the output is normal; most Wi-Fi drivers do not offer it.
- Without `-RestartAdapter`, reboot or run `Restart-NetAdapter -Name "Wi-Fi"` for the driver setting to apply.
- Some drivers hide or ignore the power saving index; the registry and adapter settings still apply.
