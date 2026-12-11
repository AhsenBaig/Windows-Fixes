<#
.SYNOPSIS
    Runtime watchdog installed by Fix_NicBootFailure.ps1. Not meant to be run by hand.

.DESCRIPTION
    Runs as SYSTEM from the "NIC Boot Watchdog" scheduled task (at startup, on resume from sleep,
    and whenever a watched adapter's driver logs an error). For every adapter listed in
    config.json it decides whether the adapter failed to start and, if so, disables and
    re-enables the device (up to MaxResets times).

    An adapter is only reset when there is evidence of a failed start:
      - the PnP device is in an error state (e.g. Code 10 "This device cannot start"), or
      - its driver logged an Error/Critical event since boot (or in the last few minutes), or
      - Kernel-PnP logged Event 411 ("problem starting") for it, or
      - TreatNotUpAsFailure is set in config.json and the adapter is not Up.
    A disconnected cable alone never causes a reset unless TreatNotUpAsFailure is enabled, and an
    adapter the user disabled is always left alone.

.PARAMETER ConfigPath
    Path to config.json written by Fix_NicBootFailure.ps1.
#>
[CmdletBinding()]
param(
    [string]$ConfigPath
)

# $PSScriptRoot is empty in parameter defaults under Windows PowerShell 5.1 -File, so resolve here.
if (-not $ConfigPath) {
    $ConfigPath = Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) 'config.json'
}

function Get-SystemEvent {
    # Get-WinEvent throws (even with SilentlyContinue) when a provider is not registered,
    # e.g. a driver service that never logs events. Treat that, and "no events", as empty.
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$Filter, [int]$MaxEvents = 0)
    $p = @{ FilterHashtable = $Filter; ErrorAction = 'Stop' }
    if ($MaxEvents -gt 0) { $p.MaxEvents = $MaxEvents }
    try { @(Get-WinEvent @p) } catch { @() }
}

function Get-NicResetDecision {
    <#
    .SYNOPSIS
        Pure decision logic: returns 'Healthy', 'Reset' or 'Ignore'.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [string]$AdapterStatus,
        [string]$PnpStatus,
        [bool]$FailureLogged,
        [bool]$TreatNotUpAsFailure,
        [int]$Attempt = 1
    )

    if ($AdapterStatus -eq 'Up') { return 'Healthy' }
    if ($Attempt -gt 1) { return 'Reset' }   # already acting on it (also re-enables if our enable failed)
    if ($AdapterStatus -eq 'Disabled' -and $PnpStatus -ne 'Error') { return 'Ignore' }  # user choice
    if ($PnpStatus -eq 'Error') { return 'Reset' }
    if ($FailureLogged) { return 'Reset' }
    if ($TreatNotUpAsFailure) { return 'Reset' }
    return 'Ignore'
}

function Test-NicFailureLogged {
    <#
    .SYNOPSIS
        True when the adapter's driver, or Kernel-PnP, logged a start failure since $Since.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)] [string]$InstanceId,
        [string]$Service,
        [Parameter(Mandatory)] [datetime]$Since
    )

    if ($Service) {
        $driverErr = Get-SystemEvent -Filter @{
            LogName = 'System'; ProviderName = $Service; Level = 1, 2; StartTime = $Since
        } -MaxEvents 1 -ErrorAction SilentlyContinue
        if ($driverErr) { return $true }
    }
    $pnp = Get-SystemEvent -Filter @{
        LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-PnP'; Id = 411; StartTime = $Since
    } -ErrorAction SilentlyContinue
    foreach ($e in $pnp) {
        if (($e.Properties | ForEach-Object { "$($_.Value)" }) -contains $InstanceId) { return $true }
    }
    return $false
}

function Invoke-NicWatchdog {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string]$Path)

    $dir     = Split-Path -Parent $Path
    $logFile = Join-Path $dir 'watchdog.log'
    function Write-WatchdogLog([string]$m) {
        '{0:yyyy-MM-dd HH:mm:ss}  {1}' -f (Get-Date), $m | Add-Content -Path $logFile -Encoding UTF8
    }

    if (-not (Test-Path $Path)) { Write-WatchdogLog "config not found: $Path"; return }
    $cfg = Get-Content $Path -Raw | ConvertFrom-Json

    $maxResets = if ($cfg.MaxResets) { [int]$cfg.MaxResets } else { 3 }
    $delay     = if ($null -ne $cfg.InitialDelaySeconds) { [int]$cfg.InitialDelaySeconds } else { 20 }

    $boot  = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
    $since = (Get-Date).AddMinutes(-10)
    if ($boot -gt $since) { $since = $boot.AddSeconds(-5) }

    # On a good boot the driver reaches Up by itself, so normally give it time first.
    # If a failure is already on record (Code 10 / driver error), act immediately instead.
    $failedNow = $false
    foreach ($a in $cfg.Adapters) {
        $pnp = Get-PnpDevice -InstanceId $a.PnPDeviceID -ErrorAction SilentlyContinue
        if (-not $pnp) { continue }
        if ("$($pnp.Status)" -eq 'Error' -or
            (Test-NicFailureLogged -InstanceId $a.PnPDeviceID -Service $a.Service -Since $since)) {
            $nic = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object PnPDeviceID -eq $a.PnPDeviceID
            if (-not $nic -or "$($nic.Status)" -ne 'Up') { $failedNow = $true }
        }
    }
    if ($failedNow) { Write-WatchdogLog 'failure already logged - acting without the initial delay' }
    else { Start-Sleep -Seconds $delay }

    foreach ($a in $cfg.Adapters) {
        $label = "$($a.Name) [$($a.InterfaceDescription)]"
        for ($attempt = 1; $attempt -le ($maxResets + 1); $attempt++) {
            $pnp = Get-PnpDevice -InstanceId $a.PnPDeviceID -ErrorAction SilentlyContinue
            if (-not $pnp) { Write-WatchdogLog "$label - device not present"; break }
            $nic = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object PnPDeviceID -eq $a.PnPDeviceID
            $status = if (-not $nic) { 'Not Present' } elseif ("$($nic.Status)") { "$($nic.Status)" } else { 'Unknown' }

            $logged = $false
            if ($attempt -eq 1 -and $status -ne 'Up') {
                $logged = Test-NicFailureLogged -InstanceId $a.PnPDeviceID -Service $a.Service -Since $since
            }
            $decision = Get-NicResetDecision -AdapterStatus $status -PnpStatus "$($pnp.Status)" `
                -FailureLogged $logged -TreatNotUpAsFailure ([bool]$cfg.TreatNotUpAsFailure) -Attempt $attempt

            if ($decision -eq 'Healthy') {
                if ($attempt -gt 1) { Write-WatchdogLog "$label - recovered after $($attempt - 1) reset(s)" }
                else { Write-WatchdogLog "$label - Up, nothing to do" }
                break
            }
            if ($decision -eq 'Ignore') {
                Write-WatchdogLog "$label - status=$status pnp=$($pnp.Status), no failure evidence - leaving it alone"
                break
            }
            if ($attempt -gt $maxResets) {
                Write-WatchdogLog "$label - still $status after $maxResets reset(s) - giving up"
                break
            }

            Write-WatchdogLog "$label - status=$status pnp=$($pnp.Status) - disable/enable attempt $attempt"
            try {
                Disable-PnpDevice -InstanceId $a.PnPDeviceID -Confirm:$false -ErrorAction Stop
                Start-Sleep -Seconds 5
                Enable-PnpDevice -InstanceId $a.PnPDeviceID -Confirm:$false -ErrorAction Stop
            } catch {
                Write-WatchdogLog "$label - reset failed: $_"
            }
            # Wait for the link to come back (up to 30 s) instead of a fixed pause.
            for ($w = 0; $w -lt 15; $w++) {
                Start-Sleep -Seconds 2
                $n = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object PnPDeviceID -eq $a.PnPDeviceID
                if ($n -and "$($n.Status)" -eq 'Up') { break }
            }
        }
    }

    $log = Get-Item $logFile -ErrorAction SilentlyContinue
    if ($log -and $log.Length -gt 1MB) {
        $tail = Get-Content $logFile -Tail 500
        $tail | Set-Content $logFile -Encoding UTF8
    }
}

# Run only when executed, not when dot-sourced (the tests dot-source this file).
if ($MyInvocation.InvocationName -ne '.') {
    try {
        Invoke-NicWatchdog -Path $ConfigPath -ErrorAction Stop
    } catch {
        $crashLog = Join-Path (Split-Path -Parent $ConfigPath) 'watchdog.log'
        '{0:yyyy-MM-dd HH:mm:ss}  ERROR: {1} (line {2})' -f (Get-Date), $_, $_.InvocationInfo.ScriptLineNumber |
            Add-Content -Path $crashLog -Encoding UTF8
        exit 1
    }
}
