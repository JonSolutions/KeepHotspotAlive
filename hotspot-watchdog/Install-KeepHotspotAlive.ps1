#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Installs the KeepHotspotAlive watchdog as a per-user scheduled task and disables the
    Mobile Hotspot idle timeout.

.DESCRIPTION
    - Copies Watchdog.ps1 to %ProgramData%\KeepHotspotAlive (writable by Administrators/SYSTEM only).
    - Backs up the original icssvc registry values once, then sets the idle-timeout values.
    - Registers a hidden logon task with no time limit, automatic restart and a single instance.
    - Starts the task and waits until the log confirms the hotspot is On.
    Safe to re-run: it stops any running instance first and never overwrites the registry backup.
    Re-launches itself in Windows PowerShell 5.1 when started from PowerShell 7.

.PARAMETER TaskName
    Scheduled task name. Default: KeepHotspotAlive.

.PARAMETER User
    Account the task runs as (DOMAIN\user). Default: the current user.

.PARAMETER PollSeconds
    Seconds between hotspot checks. Default: 10.

.PARAMETER ProfileName
    Optional connection profile (for example the upstream SSID) the hotspot should share.

.PARAMETER SkipRegistryTweak
    Do not touch the icssvc idle-timeout registry values.

.PARAMETER VerifyTimeoutSeconds
    How long to wait for the log to confirm the hotspot is On. Default: 60.

.EXAMPLE
    .\Install-KeepHotspotAlive.ps1

.EXAMPLE
    .\Install-KeepHotspotAlive.ps1 -ProfileName 'HomeWiFi' -PollSeconds 15

.NOTES
    Exit codes: 0 success, 1 failure, 3 installed but hotspot not confirmed On in time.
#>
[CmdletBinding()]
param(
    [ValidatePattern('^[^"\\/]+$')][string]$TaskName = 'KeepHotspotAlive',
    [string]$User = [Security.Principal.WindowsIdentity]::GetCurrent().Name,
    [ValidateRange(5, 3600)][int]$PollSeconds = 10,
    [ValidatePattern('^[^"]*$')][string]$ProfileName,
    [switch]$SkipRegistryTweak,
    [ValidateRange(10, 600)][int]$VerifyTimeoutSeconds = 60
)

# ---- re-launch in Windows PowerShell 5.1 if started from PowerShell 7 ------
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

$root     = Join-Path $env:ProgramData 'KeepHotspotAlive'
$logDir   = Join-Path $root 'Logs'
$logFile  = Join-Path $logDir 'watchdog.log'
$watchdog = Join-Path $root 'Watchdog.ps1'
$backup   = Join-Path $root 'registry-backup.json'
$source   = Join-Path $PSScriptRoot 'Watchdog.ps1'
$regPath  = 'HKLM:\SYSTEM\CurrentControlSet\Services\icssvc\Settings'
$desired  = [ordered]@{ PeerlessTimeoutEnabled = 0; PublicConnectionTimeout = 0 }

function Stop-Watchdog {
    Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue | Stop-ScheduledTask -ErrorAction SilentlyContinue
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { $_.CommandLine -like '*KeepHotspotAlive*Watchdog.ps1*' } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Seconds 1
}

function Invoke-Icacls {
    param([string[]]$Arguments)
    & icacls.exe @Arguments | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "icacls failed: $($Arguments -join ' ')" }
}

try {
    if (-not (Test-Path -LiteralPath $source)) { throw "Watchdog.ps1 not found next to this installer: $source" }

    Write-Host '[1/6] Stopping any running instance...'
    Stop-Watchdog

    Write-Host '[2/6] Preparing install folder (Administrators/SYSTEM write, Users read)...'
    New-Item -ItemType Directory -Path $root -Force | Out-Null
    Invoke-Icacls @($root, '/inheritance:r', '/grant:r', '*S-1-5-18:(OI)(CI)F', '*S-1-5-32-544:(OI)(CI)F', '*S-1-5-32-545:(OI)(CI)RX')
    New-Item -ItemType Directory -Path $logDir -Force | Out-Null
    Invoke-Icacls @($logDir, '/grant', "${User}:(OI)(CI)M")

    if (-not $SkipRegistryTweak) {
        Write-Host '[3/6] Backing up and applying idle-timeout registry values...'
        if (-not (Test-Path -LiteralPath $backup)) {
            $existed = Test-Path -LiteralPath $regPath
            $vals = @{}
            foreach ($n in $desired.Keys) {
                $v = $null
                if ($existed) { $v = (Get-ItemProperty -Path $regPath -Name $n -ErrorAction SilentlyContinue).$n }
                $vals[$n] = $v   # null means the value did not exist
            }
            [pscustomobject]@{ keyExisted = $existed; values = $vals } |
                ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $backup -Encoding UTF8
        }
        if (-not (Test-Path -LiteralPath $regPath)) { New-Item -Path $regPath -Force | Out-Null }
        foreach ($n in $desired.Keys) { Set-ItemProperty -Path $regPath -Name $n -Type DWord -Value $desired[$n] }
        foreach ($n in $desired.Keys) {
            $actual = (Get-ItemProperty -Path $regPath -Name $n).$n
            if ($actual -ne $desired[$n]) { throw "Registry verify failed for $n (expected $($desired[$n]), got $actual)." }
        }
    } else {
        Write-Host '[3/6] Skipping registry tweak (-SkipRegistryTweak).'
    }

    Write-Host '[4/6] Installing watchdog script...'
    Copy-Item -LiteralPath $source -Destination $watchdog -Force

    Write-Host '[5/6] Registering scheduled task...'
    $psExe  = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $wdArgs = "-File `"$watchdog`" -PollSeconds $PollSeconds"
    if ($ProfileName) { $wdArgs += " -ProfileName `"$ProfileName`"" }
    $psArgs = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden $wdArgs"
    if ([Environment]::OSVersion.Version.Build -ge 22000) {
        # Windows 11: headless conhost avoids the console window flash.
        $exe = Join-Path $env:SystemRoot 'System32\conhost.exe'
        $arg = "--headless `"$psExe`" $psArgs"
    } else {
        $exe = $psExe
        $arg = $psArgs
    }
    $action    = New-ScheduledTaskAction -Execute $exe -Argument $arg
    $trigger   = New-ScheduledTaskTrigger -AtLogOn -User $User
    $principal = New-ScheduledTaskPrincipal -UserId $User -LogonType Interactive -RunLevel Limited
    $settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -Hidden `
                    -MultipleInstances IgnoreNew -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) `
                    -ExecutionTimeLimit ([TimeSpan]::Zero)
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings `
        -Description 'Keeps Windows Mobile Hotspot on. Installed by KeepHotspotAlive.' -Force | Out-Null

    Write-Host '[6/6] Starting task and waiting for the hotspot...'
    $t0 = Get-Date
    Start-ScheduledTask -TaskName $TaskName
    $ok = $false
    $deadline = $t0.AddSeconds($VerifyTimeoutSeconds)
    while (-not $ok -and (Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 2
        if ((Test-Path -LiteralPath $logFile) -and (Get-Item -LiteralPath $logFile).LastWriteTime -ge $t0) {
            $ok = [bool](Get-Content -LiteralPath $logFile -Tail 5 | Select-String 'Hotspot (is On|started)')
        }
    }
    $state = (Get-ScheduledTask -TaskName $TaskName).State
    if ($ok) {
        Write-Host "ENABLED: task '$TaskName' is $state and the hotspot is On. Log: $logFile" -ForegroundColor Green
        exit 0
    }
    Write-Host "INSTALLED, but the hotspot was not confirmed On within $VerifyTimeoutSeconds s (task $state)." -ForegroundColor Yellow
    Write-Host "Check: Get-Content '$logFile' -Tail 20" -ForegroundColor Yellow
    exit 3
} catch {
    Write-Host "FAILED: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
