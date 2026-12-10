#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Restores the lid, sleep and hibernate settings saved by Set-AlwaysOnPower.ps1.

.DESCRIPTION
    Reads %ProgramData%\KeepHotspotAlive\power-backup-<scheme-guid>.json for the active power scheme
    (or the scheme given with -Scheme), writes the saved AC and battery values back, verifies them
    and deletes the backup so the next run takes a fresh snapshot.

.PARAMETER Scheme
    GUID of the power scheme to restore. Default: the active scheme.

.EXAMPLE
    .\Restore-AlwaysOnPower.ps1

.NOTES
    Exit codes: 0 success, 1 failure.
#>
[CmdletBinding()]
param(
    [ValidatePattern('^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$')][string]$Scheme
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
$guidPattern = '^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$'

function Get-ActiveScheme {
    $line = (& powercfg.exe /getactivescheme) -join ' '
    if ($line -match '([0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12})') { return $Matches[1].ToLower() }
    throw 'Could not determine the active power scheme.'
}

function Get-PowerIndex {
    param([string]$Scheme, [string]$Sub, [string]$Set)
    $out = & powercfg.exe /q $Scheme $Sub $Set 2>&1
    if ($LASTEXITCODE -ne 0) { return $null }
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
    if (-not $Scheme) { $Scheme = Get-ActiveScheme }
    $Scheme     = $Scheme.ToLower()
    $backupPath = Join-Path $root "power-backup-$Scheme.json"
    if (-not (Test-Path -LiteralPath $backupPath)) { throw "No backup found for scheme $Scheme ($backupPath). Nothing to restore." }

    $b = Get-Content -LiteralPath $backupPath -Raw | ConvertFrom-Json
    $settings = @($b.settings)
    foreach ($s in $settings) {
        if ($s.sub -notmatch $guidPattern -or $s.set -notmatch $guidPattern) { throw 'Backup contains an invalid setting GUID.' }
    }

    Write-Host "[1/2] Restoring $($settings.Count) setting(s) on scheme $Scheme..."
    foreach ($s in $settings) {
        Set-PowerIndex $Scheme $s.sub $s.set 'ac' ([uint32]$s.ac)
        Set-PowerIndex $Scheme $s.sub $s.set 'dc' ([uint32]$s.dc)
    }
    & powercfg.exe /setactive $Scheme
    if ($LASTEXITCODE -ne 0) { throw 'powercfg /setactive failed.' }

    Write-Host '[2/2] Verifying...'
    foreach ($s in $settings) {
        $now = Get-PowerIndex $Scheme $s.sub $s.set
        if (-not $now -or $now.ac -ne [uint32]$s.ac -or $now.dc -ne [uint32]$s.dc) {
            throw "Verify failed for '$($s.name)'."
        }
        '{0,-18} AC={1} DC={2}' -f $s.name, $now.ac, $now.dc
    }

    Remove-Item -LiteralPath $backupPath -Force
    Write-Host 'DONE: power settings restored.' -ForegroundColor Green
    exit 0
} catch {
    Write-Host "FAILED: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
