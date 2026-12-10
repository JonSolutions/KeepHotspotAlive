# Power plan: keep the laptop awake

Stops a closed or idle laptop from sleeping, so the hotspot keeps serving.

## Apply

Administrator PowerShell, in this folder:

```powershell
.\Set-AlwaysOnPower.ps1                    # on mains power only (default)
.\Set-AlwaysOnPower.ps1 -Mode AcAndBattery # also on battery
```

| Mode | Effect |
|---|---|
| `AC` | Applies on mains power; battery behaviour is untouched. Safest if the laptop ever travels |
| `AcAndBattery` | Applies on mains and battery. A closed laptop in a bag runs hot and drains the battery |

Exit codes: `0` success, `1` failure.

## What it changes

On the active power scheme:

| Setting | Value |
|---|---|
| Lid close action | Do nothing |
| Sleep after | Never |
| Hibernate after | Never |

The original values are saved once per scheme to `%ProgramData%\KeepHotspotAlive\power-backup-<scheme-guid>.json`. Each change is read back and verified. Settings the machine does not expose (for example the lid action on a desktop) are skipped with a warning.

## Restore

```powershell
.\Restore-AlwaysOnPower.ps1
```

Restores the active scheme from its backup (use `-Scheme <guid>` for another one), verifies, then deletes the backup. Both AC and battery values are written back.

## Notes

- Changing power plans later creates a different scheme; run the script again while that plan is active.
- On Modern Standby (S0ix) laptops, firmware may still sleep the machine. If the hotspot dies on lid close, check `powercfg /a` and your vendor's BIOS and power settings.
- Display-off timeouts are not touched; the screen can still turn off.
