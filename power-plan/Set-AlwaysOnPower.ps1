#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Keeps a laptop awake with the lid closed: lid action "Do nothing", sleep never, hibernate never.

.DESCRIPTION
    Changes three settings of the active power scheme:
      - Lid close action        -> Do nothing
      - Sleep after             -> Never
      - Hibernate after         -> Never
    The original values for that scheme are saved once to
    %ProgramData%\KeepHotspotAlive\power-backup-<scheme-guid>.json, every change is read back and
    verified, and Restore-AlwaysOnPower.ps1 puts everything back.

.PARAMETER Mode
    AC             Apply on mains power only; battery behaviour is untouched (default, safest).
    AcAndBattery   Apply on mains and battery. A closed laptop in a bag will run hot and drain the battery.

.EXAMPLE
    .\Set-AlwaysOnPower.ps1

.EXAMPLE
    .\Set-AlwaysOnPower.ps1 -Mode AcAndBattery

.NOTES
    Modern Standby (S0ix) laptops may sleep regardless of some timeouts; firmware decides.
    Exit codes: 0 success, 1 failure.
#>
[CmdletBinding()]
param(
    [ValidateSet('AC', 'AcAndBattery')][string]$Mode = 'AC'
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

$root = Join-Path $env:ProgramData 'KeepHotspotAlive'
$items = @(
    @{ Name = 'Lid close action'; Sub = '4f971e89-eebd-4455-a8de-9e59040e7347'; Set = '5ca83367-6e45-459f-a27b-476b1d01c936'; Value = 0 },
    @{ Name = 'Sleep after';      Sub = '238c9fa8-0aad-41ed-83f4-97be242c8f20'; Set = '29f6c1db-86da-48c5-9fdb-f2b67b1f44da'; Value = 0 },
    @{ Name = 'Hibernate after';  Sub = '238c9fa8-0aad-41ed-83f4-97be242c8f20'; Set = '9d7815a6-7ee4-497e-8888-515a05f02364'; Value = 0 }
)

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

function Get-PowerIndex {
    param([string]$Scheme, [string]$Sub, [string]$Set)
    $out = & powercfg.exe /q $Scheme $Sub $Set 2>&1
    if ($LASTEXITCODE -ne 0) { return $null }
    # Locale-independent: the last two 0x........ values are the AC then DC index.
    $hex = @([regex]::Matches(($out -join "`n"), '0x[0-9a-fA-F]{8}') | ForEach-Object { $_.Value })
    if ($hex.Count -lt 2) { return $null }
    [pscustomobject]@{ ac = [Convert]::ToUInt32($hex[-2], 16); dc = [Convert]::ToUInt32($hex[-1], 16) }
}

function Set-PowerIndex {
    param([string]$Scheme, [string]$Sub, [string]$Set, [ValidateSet('ac', 'dc')][string]$Kind, [uint32]$Value)
    & powercfg.exe "/set${Kind}valueindex" $Scheme $Sub $Set $Value
    if ($LASTEXITCODE -ne 0) { throw "powercfg /set${Kind}valueindex failed for setting $Set." }
}

try {
    Initialize-Root
    $scheme     = Get-ActiveScheme
    $backupPath = Join-Path $root "power-backup-$scheme.json"

    Write-Host "[1/3] Reading current values for scheme $scheme..."
    $current = @()
    foreach ($i in $items) {
        $idx = Get-PowerIndex $scheme $i.Sub $i.Set
        if (-not $idx) { Write-Warning "'$($i.Name)' is not available on this system; skipping."; continue }
        $current += [pscustomobject]@{ name = $i.Name; sub = $i.Sub; set = $i.Set; ac = $idx.ac; dc = $idx.dc; value = $i.Value }
    }
    if ($current.Count -eq 0) { throw 'None of the power settings are available on this system.' }

    if (-not (Test-Path -LiteralPath $backupPath)) {
        [pscustomobject]@{ schema = 1; scheme = $scheme; created = (Get-Date).ToString('s'); settings = $current } |
            ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $backupPath -Encoding UTF8
        Write-Host "      Backup saved: $backupPath"
    } else {
        Write-Host '      Backup already exists; keeping the original values.'
    }

    Write-Host "[2/3] Applying ($Mode)..."
    foreach ($c in $current) {
        Set-PowerIndex $scheme $c.sub $c.set 'ac' $c.value
        if ($Mode -eq 'AcAndBattery') { Set-PowerIndex $scheme $c.sub $c.set 'dc' $c.value }
    }
    & powercfg.exe /setactive $scheme
    if ($LASTEXITCODE -ne 0) { throw 'powercfg /setactive failed.' }

    Write-Host '[3/3] Verifying...'
    foreach ($c in $current) {
        $now = Get-PowerIndex $scheme $c.sub $c.set
        if (-not $now -or $now.ac -ne $c.value) { throw "Verify failed: '$($c.name)' AC value is not $($c.value)." }
        if ($Mode -eq 'AcAndBattery' -and $now.dc -ne $c.value) { throw "Verify failed: '$($c.name)' battery value is not $($c.value)." }
        '{0,-18} AC={1} DC={2}' -f $c.name, $now.ac, $now.dc
    }
    Write-Host "DONE: always-on power settings applied ($Mode)." -ForegroundColor Green
    exit 0
} catch {
    Write-Host "FAILED: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
