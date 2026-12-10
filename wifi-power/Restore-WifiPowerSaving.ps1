#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Restores the Wi-Fi power settings saved by Set-WifiPowerSaving.ps1.

.DESCRIPTION
    Puts back the driver PnPCapabilities value, SelectiveSuspend and DeviceSleepOnDisconnect for each
    saved adapter, and the Wireless Adapter power saving index (AC and battery) for the saved power
    schemes. Verifies the registry and powercfg values, then deletes the backup so the next run of
    Set-WifiPowerSaving.ps1 takes a fresh snapshot.

.PARAMETER RestartAdapter
    Restart the restored adapter(s) so the driver setting applies immediately.

.EXAMPLE
    .\Restore-WifiPowerSaving.ps1 -RestartAdapter

.NOTES
    Exit codes: 0 success, 1 failure.
#>
[CmdletBinding()]
param(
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
$subGroup   = '19cbb8fa-5279-450e-9fac-8a3d5fedd0c1'
$setting    = '12bbebe6-58d6-4636-95bb-3217ef867c1a'

function Get-ActiveScheme {
    $line = (& powercfg.exe /getactivescheme) -join ' '
    if ($line -match '([0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12})') { return $Matches[1].ToLower() }
    throw 'Could not determine the active power scheme.'
}

function ConvertFrom-PowerText {
    param([string]$Text)
    $hex = @([regex]::Matches($Text, '0x[0-9a-fA-F]{8}') | ForEach-Object { $_.Value })
    if ($hex.Count -lt 2) { return $null }
    [pscustomobject]@{ ac = [Convert]::ToUInt32($hex[-2], 16); dc = [Convert]::ToUInt32($hex[-1], 16) }
}

function Get-PowerIndex {
    param([string]$Scheme)
    $out = & powercfg.exe /q $Scheme $subGroup $setting 2>&1
    if ($LASTEXITCODE -ne 0) { throw 'powercfg could not read the Wireless Adapter power setting.' }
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
}

try {
    if (-not (Test-Path -LiteralPath $backupPath)) { throw "No backup found at $backupPath. Nothing to restore." }
    $b = Get-Content -LiteralPath $backupPath -Raw | ConvertFrom-Json
    $first = @($b)[0]
    if ($first -and $first.PSObject.Properties['schema']) {
        $adapters = @($b.adapters)
        $power    = @($b.powercfg)
    } else {
        $adapters = @($b)
        $power    = @()
        if (Test-Path -LiteralPath $legacyText) {
            $r = ConvertFrom-PowerText (Get-Content -LiteralPath $legacyText -Raw)
            if ($r) { $power = @([pscustomobject]@{ scheme = (Get-ActiveScheme); ac = $r.ac; dc = $r.dc }) }
        }
    }

    Write-Host '[1/3] Restoring adapter settings...'
    foreach ($s in $adapters) {
        if ($s.keyName -notmatch '^\d{4}$') { throw "Backup contains an unexpected driver key name: $($s.keyName)" }
        $path = Join-Path $classKey $s.keyName
        if (-not (Test-Path -LiteralPath $path)) { Write-Warning "Driver key $($s.keyName) no longer exists; skipping '$($s.name)'."; continue }
        if ($null -eq $s.pnpCapabilities) {
            Remove-ItemProperty -Path $path -Name PnPCapabilities -ErrorAction SilentlyContinue
        } else {
            Set-ItemProperty -Path $path -Name PnPCapabilities -Type DWord -Value ([int]$s.pnpCapabilities)
        }
        foreach ($p in 'SelectiveSuspend', 'DeviceSleepOnDisconnect') {
            $saved = if ($p -eq 'SelectiveSuspend') { $s.selectiveSuspend } else { $s.deviceSleepOnDisconnect }
            if ($saved -eq 'Enabled') {
                try {
                    $a = @{ Name = $s.name; NoRestart = $true }
                    $a[$p] = 'Enabled'
                    Set-NetAdapterPowerManagement @a
                } catch {
                    Write-Warning "Could not re-enable $p on '$($s.name)': $($_.Exception.Message)"
                }
            }
        }
    }

    Write-Host '[2/3] Restoring Wireless Adapter power saving mode...'
    foreach ($p in $power) {
        Set-PowerIndex -Scheme $p.scheme -Ac ([uint32]$p.ac) -Dc ([uint32]$p.dc)
    }
    & powercfg.exe /setactive (Get-ActiveScheme)
    if ($LASTEXITCODE -ne 0) { throw 'powercfg /setactive failed.' }

    Write-Host '[3/3] Verifying...'
    foreach ($s in $adapters) {
        $path = Join-Path $classKey $s.keyName
        if (-not (Test-Path -LiteralPath $path)) { continue }
        $v = (Get-ItemProperty -Path $path -Name PnPCapabilities -ErrorAction SilentlyContinue).PnPCapabilities
        if ($null -eq $s.pnpCapabilities) { if ($null -ne $v) { throw "Verify failed: PnPCapabilities should be absent on '$($s.name)'." } }
        elseif ($v -ne [int]$s.pnpCapabilities) { throw "Verify failed: PnPCapabilities is $v, expected $($s.pnpCapabilities) on '$($s.name)'." }
    }
    foreach ($p in $power) {
        $now = Get-PowerIndex $p.scheme
        if ($now.ac -ne [uint32]$p.ac -or $now.dc -ne [uint32]$p.dc) { throw "Verify failed: power index on scheme $($p.scheme) is AC=$($now.ac) DC=$($now.dc)." }
    }

    Remove-Item -LiteralPath $backupPath -Force
    Remove-Item -LiteralPath $legacyText -Force -ErrorAction SilentlyContinue

    if ($RestartAdapter) {
        foreach ($s in $adapters) { Restart-NetAdapter -Name $s.name -Confirm:$false -ErrorAction SilentlyContinue }
    } else {
        Write-Host 'Reboot or run Restart-NetAdapter for the driver setting to take effect.'
    }
    Write-Host 'DONE: Wi-Fi power settings restored.' -ForegroundColor Green
    exit 0
} catch {
    Write-Host "FAILED: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
