# Hotspot watchdog

A hidden scheduled task that keeps the Windows Mobile Hotspot switched on, plus the registry values that disable the hotspot idle timeout.

## Install

Administrator PowerShell, in this folder:

```powershell
.\Install-KeepHotspotAlive.ps1
```

Options:

```powershell
.\Install-KeepHotspotAlive.ps1 -ProfileName 'HomeWiFi' -PollSeconds 15
.\Install-KeepHotspotAlive.ps1 -SkipRegistryTweak
```

| Parameter | Default | Meaning |
|---|---|---|
| `-TaskName` | `KeepHotspotAlive` | Scheduled task name |
| `-User` | current user | Account the task runs as (`DOMAIN\user`) |
| `-PollSeconds` | `10` | Seconds between checks |
| `-ProfileName` | auto | Connection profile (upstream SSID) to share |
| `-SkipRegistryTweak` | off | Do not change the icssvc registry values |
| `-VerifyTimeoutSeconds` | `60` | How long to wait for the hotspot to confirm On |

Exit codes: `0` success, `1` failure, `3` installed but hotspot not confirmed On in time.

## What it does

1. Stops any running instance (safe to re-run).
2. Creates `%ProgramData%\KeepHotspotAlive`, writable only by Administrators and SYSTEM.
3. Backs up `PeerlessTimeoutEnabled` and `PublicConnectionTimeout` under `HKLM\SYSTEM\CurrentControlSet\Services\icssvc\Settings` once, sets both to `0`, and reads them back.
4. Copies `Watchdog.ps1` and registers a logon task: current user, no execution time limit, restart on failure, single instance, hidden (headless conhost on Windows 11 to avoid a console flash).
5. Starts the task and waits for the log to show `Hotspot is On` or `Hotspot started`.

## How the watchdog behaves

- Checks the tethering state every `PollSeconds`; starts the hotspot when it is off.
- Upstream profile order: `-ProfileName`, the current internet profile, then any Ethernet/Wi-Fi/cellular profile with connectivity. VPN and virtual adapters are never chosen.
- Checks the `StartTethering` result and logs the error text on failure; retries with exponential backoff (up to 5 minutes).
- A named mutex blocks duplicate instances.
- Log: `%ProgramData%\KeepHotspotAlive\Logs\watchdog.log`, rotated at 1 MB, identical consecutive lines suppressed.

Expect a few `WiFiDeviceOff` errors for about a minute after the Wi-Fi adapter restarts; the watchdog recovers on its own.

## Check status

```powershell
Get-ScheduledTask -TaskName KeepHotspotAlive | Format-List TaskName, State
Get-Content "$env:ProgramData\KeepHotspotAlive\Logs\watchdog.log" -Tail 20
```

## Uninstall

```powershell
.\Uninstall-KeepHotspotAlive.ps1
```

Stops and removes the task, restores the original registry values from the backup, and deletes the watchdog, logs and registry backup. Backups belonging to the other components are left alone. Use `-KeepRegistry` to leave the registry values as they are.

## Troubleshooting

| Log line | Meaning |
|---|---|
| `No usable upstream connection profile` | No internet or suitable network; the hotspot needs an upstream connection |
| `Tethering is not available ... capability: ...` | Disabled by policy, carrier or SKU; not fixable by this script |
| `StartTethering returned WiFiDeviceOff` | Wi-Fi radio is off or still starting; check airplane mode and the Wi-Fi toggle |
| `StartTethering returned OperationInProgress` | A previous start or stop is still finishing; it retries automatically |
| `StartTethering returned NetworkLimitedConnectivity` | The upstream network has no real internet access |
