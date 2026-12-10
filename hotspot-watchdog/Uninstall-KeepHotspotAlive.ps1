#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Removes the KeepHotspotAlive task and watchdog, and restores the original icssvc registry values.

.DESCRIPTION
    Stops the task and any running watchdog, unregisters the task, restores the registry values saved
    by the installer, and deletes the watchdog, its logs and the registry backup. Other files in
    %ProgramData%\KeepHotspotAlive (for example the Wi-Fi and power-plan backups) are left alone, and
    the folder itself is only removed when it is empty.

.PARAMETER TaskName
    Scheduled task name. Default: KeepHotspotAlive.

.PARAMETER KeepRegistry
    Leave the idle-timeout registry values as they are.

.EXAMPLE
    .\Uninstall-KeepHotspotAlive.ps1

.NOTES
    Exit codes: 0 success, 1 failure.
#>
[CmdletBinding()]
param(
    [ValidatePattern('^[^"\\/]+$')][string]$TaskName = 'KeepHotspotAlive',
    [switch]$KeepRegistry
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

$root    = Join-Path $env:ProgramData 'KeepHotspotAlive'
$backup  = Join-Path $root 'registry-backup.json'
$regPath = 'HKLM:\SYSTEM\CurrentControlSet\Services\icssvc\Settings'
$allowed = @('PeerlessTimeoutEnabled', 'PublicConnectionTimeout')

try {
    Write-Host '[1/4] Stopping task and watchdog...'
    Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue | Stop-ScheduledTask -ErrorAction SilentlyContinue
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { $_.CommandLine -like '*KeepHotspotAlive*Watchdog.ps1*' } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Seconds 1

    Write-Host '[2/4] Removing scheduled task...'
    if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    }

    Write-Host '[3/4] Restoring registry values...'
    $restored = $false
    if ($KeepRegistry) {
        Write-Host '      Skipped (-KeepRegistry).'
    } elseif (-not (Test-Path -LiteralPath $backup)) {
        Write-Host '      No registry backup found; registry left unchanged.' -ForegroundColor Yellow
    } else {
        $b = Get-Content -LiteralPath $backup -Raw | ConvertFrom-Json
        foreach ($p in $b.values.PSObject.Properties) {
            if ($allowed -notcontains $p.Name) { continue }
            if ($null -eq $p.Value) {
                if (Test-Path -LiteralPath $regPath) { Remove-ItemProperty -Path $regPath -Name $p.Name -ErrorAction SilentlyContinue }
            } else {
                if (-not (Test-Path -LiteralPath $regPath)) { New-Item -Path $regPath -Force | Out-Null }
                Set-ItemProperty -Path $regPath -Name $p.Name -Type DWord -Value ([int]$p.Value)
            }
        }
        if (-not $b.keyExisted -and (Test-Path -LiteralPath $regPath)) {
            $k = Get-Item -LiteralPath $regPath
            if ($k.ValueCount -eq 0 -and $k.SubKeyCount -eq 0) { Remove-Item -LiteralPath $regPath -Force }
        }
        $restored = $true
        Write-Host '      Restored from backup.'
    }

    Write-Host '[4/4] Removing files...'
    foreach ($f in 'Watchdog.ps1') { Remove-Item -LiteralPath (Join-Path $root $f) -Force -ErrorAction SilentlyContinue }
    Remove-Item -LiteralPath (Join-Path $root 'Logs') -Recurse -Force -ErrorAction SilentlyContinue
    if ($restored) { Remove-Item -LiteralPath $backup -Force -ErrorAction SilentlyContinue }
    if ((Test-Path -LiteralPath $root) -and -not (Get-ChildItem -LiteralPath $root -Force)) {
        Remove-Item -LiteralPath $root -Force
    }

    Write-Host 'UNINSTALLED. Reboot to fully revert the idle timeout.' -ForegroundColor Green
    exit 0
} catch {
    Write-Host "FAILED: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
