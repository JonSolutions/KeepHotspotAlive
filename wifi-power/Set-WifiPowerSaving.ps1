#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Stops Windows from powering down the Wi-Fi adapter to save energy.

.DESCRIPTION
    For each physical 802.11 adapter (detected by media type, not by name):
      - clears "Allow the computer to turn off this device to save power" (driver PnPCapabilities = 24)
      - disables SelectiveSuspend and DeviceSleepOnDisconnect where the driver supports them
    And for the active power scheme:
      - sets Wireless Adapter > Power Saving Mode to Maximum Performance on AC and battery.
    Original values are saved once to %ProgramData%\KeepHotspotAlive\wifi-power-backup.json so that
    Restore-WifiPowerSaving.ps1 can undo everything. Every change is read back and verified.

.PARAMETER AdapterName
    Optional wildcard filter on the adapter name (for example 'Wi-Fi*'). Default: all physical Wi-Fi adapters.

.PARAMETER RestartAdapter
    Restart the adapter(s) afterwards so the driver setting applies immediately. This briefly drops the
    connection (and the hotspot, which the watchdog brings back). Without it, reboot or restart manually.

.EXAMPLE
    .\Set-WifiPowerSaving.ps1

.EXAMPLE
    .\Set-WifiPowerSaving.ps1 -RestartAdapter

.NOTES
    Exit codes: 0 success, 1 failure.
#>
[CmdletBinding()]
param(
    [string]$AdapterName,
    [switch]$RestartAdapter
)

if ($PSVersionTable.PSEdition -ne 'Desktop') {
    $ps51 = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath)
    foreach ($kv in $PSBoundParameters.GetEnumerator()) {
        if ($kv.Value -is [switch]) { if ($kv.Value.IsPresent) { $argList += "-$($kv.Key)" } }
        else { $argList += "-$($kv.Key)"; $argList += [string]$kv.Value }
    }
    & $ps51 @argList
    exit $LASTEXITCODE
}

$ErrorActionPreference = 'Stop'

$root       = Join-Path $env:ProgramData 'KeepHotspotAlive'
$backupPath = Join-Path $root 'wifi-power-backup.json'
$legacyText = Join-Path $root 'powercfg-before.txt'
$classKey   = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e972-e325-11ce-bfc1-08002be10318}'
$subGroup   = '19cbb8fa-5279-450e-9fac-8a3d5fedd0c1'   # Wireless Adapter Settings
$setting    = '12bbebe6-58d6-4636-95bb-3217ef867c1a'   # Power Saving Mode (0 = Maximum Performance)
$pnpValue   = 24                                       # 0x18: no power-off, no wake permission

# ---- helpers ---------------------------------------------------------------
function Initialize-Root {
    if (Test-Path -LiteralPath $root) { return }
    New-Item -ItemType Directory -Path $root -Force | Out-Null
    & icacls.exe $root /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'icacls failed on the data folder.' }
}

function Get-ActiveScheme {
    $line = (& powercfg.exe /getactivescheme) -join ' '
    if ($line -match '([0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12})') { return $Matches[1].ToLower() }
    throw 'Could not determine the active power scheme.'
}

function ConvertFrom-PowerText {
    param([string]$Text)
    # Locale-independent: the last two 0x........ values are the AC then DC index.
    $hex = @([regex]::Matches($Text, '0x[0-9a-fA-F]{8}') | ForEach-Object { $_.Value })
    if ($hex.Count -lt 2) { return $null }
    [pscustomobject]@{ ac = [Convert]::ToUInt32($hex[-2], 16); dc = [Convert]::ToUInt32($hex[-1], 16) }
}

function Get-PowerIndex {
    param([string]$Scheme)
    $out = & powercfg.exe /q $Scheme $subGroup $setting 2>&1
    if ($LASTEXITCODE -ne 0) { throw 'powercfg could not read the Wireless Adapter power setting on this system.' }
    $r = ConvertFrom-PowerText ($out -join "`n")
    if (-not $r) { throw 'Could not parse powercfg output.' }
    $r
}

function Set-PowerIndex {
    param([string]$Scheme, [uint32]$Ac, [uint32]$Dc)
    & powercfg.exe /setacvalueindex $Scheme $subGroup $setting $Ac
    if ($LASTEXITCODE -ne 0) { throw 'powercfg /setacvalueindex failed.' }
    & powercfg.exe /setdcvalueindex $Scheme $subGroup $setting $Dc
    if ($LASTEXITCODE -ne 0) { throw 'powercfg /setdcvalueindex failed.' }
    & powercfg.exe /setactive $Scheme
    if ($LASTEXITCODE -ne 0) { throw 'powercfg /setactive failed.' }
}

function Get-AdapterKey {
    param([string]$Guid)
    foreach ($k in Get-ChildItem -Path $classKey) {
        $id = (Get-ItemProperty -Path $k.PSPath -Name NetCfgInstanceId -ErrorAction SilentlyContinue).NetCfgInstanceId
        if ($id -and $id -eq $Guid) { return $k }
    }
    return $null
}

function Read-Backup {
    $empty = [pscustomobject]@{ schema = 2; adapters = @(); powercfg = @() }
    if (-not (Test-Path -LiteralPath $backupPath)) { return $empty }
    $b = Get-Content -LiteralPath $backupPath -Raw | ConvertFrom-Json
    $first = @($b)[0]
    if ($first -and $first.PSObject.Properties['schema']) {
        return [pscustomobject]@{ schema = 2; adapters = @($b.adapters); powercfg = @($b.powercfg) }
    }
    # Legacy format: a bare array of adapters; power values live in powercfg-before.txt.
    $pc = @()
    if (Test-Path -LiteralPath $legacyText) {
        $r = ConvertFrom-PowerText (Get-Content -LiteralPath $legacyText -Raw)
        if ($r) { $pc = @([pscustomobject]@{ scheme = (Get-ActiveScheme); ac = $r.ac; dc = $r.dc }) }
    }
    [pscustomobject]@{ schema = 2; adapters = @($b); powercfg = $pc }
}

try {
    $nics = @(Get-NetAdapter -Physical | Where-Object { $_.PhysicalMediaType -like '*802.11*' })
    if ($AdapterName) { $nics = @($nics | Where-Object { $_.Name -like $AdapterName }) }
    if ($nics.Count -eq 0) { throw 'No matching physical Wi-Fi adapter found.' }

    Initialize-Root
    $scheme = Get-ActiveScheme
    $backup = Read-Backup
    $dirty  = $false

    Write-Host '[1/4] Saving original values (first run only)...'
    if (-not ($backup.powercfg | Where-Object { $_.scheme -eq $scheme })) {
        $cur = Get-PowerIndex $scheme
        $backup.powercfg = @($backup.powercfg) + [pscustomobject]@{ scheme = $scheme; ac = $cur.ac; dc = $cur.dc }
        $dirty = $true
    }
    $targets = @()
    foreach ($nic in $nics) {
        $key = Get-AdapterKey $nic.InterfaceGuid
        if (-not $key) { throw "No driver registry key found for adapter '$($nic.Name)'." }
        $targets += [pscustomobject]@{ Nic = $nic; Key = $key }
        if (-not ($backup.adapters | Where-Object { $_.keyName -eq $key.PSChildName })) {
            $pm  = $null
            try { $pm = Get-NetAdapterPowerManagement -Name $nic.Name } catch { Write-Warning "Cannot read power management for '$($nic.Name)': $($_.Exception.Message)" }
            $pnp = (Get-ItemProperty -Path $key.PSPath -Name PnPCapabilities -ErrorAction SilentlyContinue).PnPCapabilities
            $backup.adapters = @($backup.adapters) + [pscustomobject]@{
                name = $nic.Name; keyName = $key.PSChildName; pnpCapabilities = $pnp
                selectiveSuspend = $(if ($pm) { "$($pm.SelectiveSuspend)" } else { $null })
                deviceSleepOnDisconnect = $(if ($pm) { "$($pm.DeviceSleepOnDisconnect)" } else { $null })
            }
            $dirty = $true
        }
    }
    if ($dirty -or -not (Test-Path -LiteralPath $backupPath)) {
        $backup | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $backupPath -Encoding UTF8
    }

    Write-Host '[2/4] Disabling adapter power-off...'
    foreach ($t in $targets) {
        Set-ItemProperty -Path $t.Key.PSPath -Name PnPCapabilities -Type DWord -Value $pnpValue
        $pm = $null
        try { $pm = Get-NetAdapterPowerManagement -Name $t.Nic.Name } catch { }
        foreach ($p in 'SelectiveSuspend', 'DeviceSleepOnDisconnect') {
            if ($pm -and "$($pm.$p)" -eq 'Enabled') {
                try {
                    $a = @{ Name = $t.Nic.Name; NoRestart = $true }
                    $a[$p] = 'Disabled'
                    Set-NetAdapterPowerManagement @a
                } catch {
                    Write-Warning "Could not disable $p on '$($t.Nic.Name)': $($_.Exception.Message)"
                }
            }
        }
    }

    Write-Host '[3/4] Setting Wireless Adapter power saving to Maximum Performance...'
    Set-PowerIndex -Scheme $scheme -Ac 0 -Dc 0

    Write-Host '[4/4] Verifying...'
    foreach ($t in $targets) {
        $v = (Get-ItemProperty -Path $t.Key.PSPath -Name PnPCapabilities).PnPCapabilities
        if ($v -ne $pnpValue) { throw "Verify failed: PnPCapabilities is $v on '$($t.Nic.Name)'." }
        try { Get-NetAdapterPowerManagement -Name $t.Nic.Name | Format-List Name, SelectiveSuspend, DeviceSleepOnDisconnect } catch { }
    }
    $now = Get-PowerIndex $scheme
    if ($now.ac -ne 0 -or $now.dc -ne 0) { throw "Verify failed: power saving index is AC=$($now.ac) DC=$($now.dc), expected 0/0." }

    if ($RestartAdapter) {
        foreach ($t in $targets) { Restart-NetAdapter -Name $t.Nic.Name -Confirm:$false }
        Write-Host 'Adapter(s) restarted. The hotspot may take about a minute to return.'
    } else {
        Write-Host 'Reboot or run Restart-NetAdapter for the driver setting to take effect.'
    }
    Write-Host 'DONE: Wi-Fi power saving disabled.' -ForegroundColor Green
    exit 0
} catch {
    Write-Host "FAILED: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
