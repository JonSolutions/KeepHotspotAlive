#Requires -Version 5.1
<#
.SYNOPSIS
    Keeps the Windows Mobile Hotspot switched on. Run by the KeepHotspotAlive scheduled task.

.DESCRIPTION
    Polls the tethering state and starts the hotspot whenever it is off. Failures are logged
    (never swallowed) and retried with exponential backoff. A named mutex prevents duplicate
    instances. The log is written to .\Logs\watchdog.log next to this script and rotated at 1 MB.

    Windows PowerShell 5.1 only: the WinRT projection used here does not work in PowerShell 7.

.PARAMETER PollSeconds
    Seconds between checks while healthy. Also the base unit of the failure backoff.

.PARAMETER MaxBackoffSeconds
    Upper bound for the delay between retries while failing.

.PARAMETER ProfileName
    Optional name of the connection profile to share (for example the SSID of the upstream Wi-Fi).
    If it is not found or has no connectivity, automatic selection is used instead.
#>
[CmdletBinding()]
param(
    [ValidateRange(5, 3600)][int]$PollSeconds = 10,
    [ValidateRange(30, 3600)][int]$MaxBackoffSeconds = 300,
    [string]$ProfileName
)

$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSEdition -ne 'Desktop') { exit 2 }

$LogDir  = Join-Path $PSScriptRoot 'Logs'
$LogFile = Join-Path $LogDir 'watchdog.log'
$script:lastLine = ''

function Write-Log {
    param([string]$Level, [string]$Message)
    $line = "$Level $Message"
    if ($line -eq $script:lastLine) { return }   # do not repeat identical consecutive lines
    $script:lastLine = $line
    try {
        if (-not (Test-Path -LiteralPath $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force | Out-Null }
        if ((Test-Path -LiteralPath $LogFile) -and (Get-Item -LiteralPath $LogFile).Length -gt 1MB) {
            Move-Item -LiteralPath $LogFile -Destination "$LogFile.old" -Force
        }
        Add-Content -LiteralPath $LogFile -Value ('{0:yyyy-MM-dd HH:mm:ss} {1}' -f (Get-Date), $line) -Encoding UTF8
    } catch {
        # Logging must never take the watchdog down.
    }
}

# ---- single instance -------------------------------------------------------
$mutex = New-Object System.Threading.Mutex($false, 'Global\KeepHotspotAlive')
$owned = $false
try { $owned = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $owned = $true }
if (-not $owned) {
    Write-Log 'INFO' 'Another instance is already running; exiting.'
    $mutex.Dispose()
    exit 0
}

# ---- WinRT plumbing --------------------------------------------------------
Add-Type -AssemblyName System.Runtime.WindowsRuntime
$asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and
    $_.GetParameters().Count -eq 1 -and
    $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
} | Select-Object -First 1

$null = [Windows.Networking.Connectivity.NetworkInformation, Windows.Networking.Connectivity, ContentType = WindowsRuntime]
$null = [Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager, Windows.Networking.NetworkOperators, ContentType = WindowsRuntime]
$null = [Windows.Networking.NetworkOperators.NetworkOperatorTetheringOperationResult, Windows.Networking.NetworkOperators, ContentType = WindowsRuntime]

function Await-WinRT {
    param($Operation, [Type]$ResultType, [int]$TimeoutMs = 30000)
    $task = $asTask.MakeGenericMethod($ResultType).Invoke($null, @($Operation))
    if (-not $task.Wait($TimeoutMs)) { throw 'WinRT operation timed out.' }
    $task.Result
}

# Preference order: named profile, the current internet profile, then any Ethernet/Wi-Fi/cellular
# profile with connectivity. VPN, tunnel and virtual adapter types are never chosen.
# IANA interface types: 6 Ethernet, 71 Wi-Fi, 243/244 WWAN.
function Get-UpstreamProfile {
    $net = [Windows.Networking.Connectivity.NetworkInformation]
    if ($ProfileName) {
        foreach ($c in $net::GetConnectionProfiles()) {
            if ($c.ProfileName -eq $ProfileName -and $c.GetNetworkConnectivityLevel() -ne 'None') { return $c }
        }
    }
    $p = $net::GetInternetConnectionProfile()
    if ($p) { return $p }
    foreach ($c in $net::GetConnectionProfiles()) {
        try {
            $t = [int]$c.NetworkAdapter.IanaInterfaceType
            if ($c.GetNetworkConnectivityLevel() -ne 'None' -and ($t -in 6, 71, 243, 244)) { return $c }
        } catch {
            # Profile without an adapter; skip it.
        }
    }
    return $null
}

# ---- main loop -------------------------------------------------------------
$tm       = [Windows.Networking.NetworkOperators.NetworkOperatorTetheringManager]
$failures = 0
Write-Log 'INFO' "Watchdog started (PID $PID)."
try {
    while ($true) {
        $delay = $PollSeconds
        try {
            $conn = Get-UpstreamProfile
            if (-not $conn) {
                Write-Log 'WARN' 'No usable upstream connection profile; waiting.'
                $failures = 0
            } else {
                $mgr = $tm::CreateFromConnectionProfile($conn)
                if ($mgr.TetheringOperationalState -eq 'On') {
                    Write-Log 'INFO' 'Hotspot is On.'
                    $failures = 0
                } else {
                    $cap = $tm::GetTetheringCapabilityFromConnectionProfile($conn)
                    if ($cap -ne 'Enabled') { throw "Tethering is not available on this profile (capability: $cap)." }
                    Write-Log 'INFO' "Hotspot state is $($mgr.TetheringOperationalState); starting."
                    $res = Await-WinRT ($mgr.StartTetheringAsync()) ([Windows.Networking.NetworkOperators.NetworkOperatorTetheringOperationResult])
                    if ($res.Status -eq 'Success') {
                        Write-Log 'INFO' 'Hotspot started.'
                        $failures = 0
                    } else {
                        throw "StartTethering returned $($res.Status): $($res.AdditionalErrorMessage)"
                    }
                }
            }
        } catch {
            $failures++
            Write-Log 'ERROR' $_.Exception.GetBaseException().Message
            $delay = [int][Math]::Min($MaxBackoffSeconds, $PollSeconds * [Math]::Pow(2, [Math]::Min($failures, 5)))
        }
        Start-Sleep -Seconds $delay
    }
} finally {
    Write-Log 'INFO' 'Watchdog stopping.'
    try { $mutex.ReleaseMutex() } catch { }
    $mutex.Dispose()
}
