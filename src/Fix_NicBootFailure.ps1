<#
.SYNOPSIS
    Network adapter fails to start after boot or sleep (any vendor) - diagnose, power tweaks, self-healing watchdog

.DESCRIPTION
    Symptom: after a boot (or resume from sleep) a wired or wireless adapter has no network until it
    is disabled and re-enabled in Device Manager. Typical evidence in the System event log:
      - the adapter's own driver logs an Error, e.g. Intel e1cexpress Event 24
        "PROBLEM: Unable to start the network adapter", or
      - Kernel-PnP Event 411 "device had a problem starting", or
      - Device Manager shows the adapter with Code 10 / an error state.
    Usually a timing race: the driver initialises before the PHY / firmware is ready. It is common
    on older Intel (82579, I217/I218/I219), Realtek, Killer and USB adapters on Windows 10/11.

    The script works with any vendor. It finds the affected adapter(s) from that evidence, then:
      1. Turns off the adapter's power-saving features that are known to cause it, when the driver
         offers them (Energy Efficient Ethernet, Green Ethernet, Reduce Speed On Power Down,
         System Idle Power Saver, Ultra Low Power, Selective Suspend, ...) and stops Windows from
         powering the device off. The original values are saved and restored by -Uninstall.
      2. Installs a SYSTEM scheduled task "NIC Boot Watchdog" (at startup, on resume from sleep, and
         when the driver logs an error) that disables/re-enables the adapter, up to 3 times, but
         only when there is evidence of a failed start. An unplugged cable does not cause resets.
         Log: C:\ProgramData\WindowsFixes\NicWatchdog\watchdog.log

.PARAMETER Diagnose
    Read-only report of every physical adapter: driver, current state, and how often it failed to
    start in the last -Days days. Changes nothing.

.PARAMETER AdapterName
    Adapter name(s) as shown by Get-NetAdapter (e.g. "Ethernet"). Default: every physical adapter
    with failure evidence in the last -Days days.

.PARAMETER Days
    How far back to look in the event log for failures. Default 30.

.PARAMETER TreatDisconnectedAsFailure
    Also reset an adapter that is not Up after boot even when no failure was logged. Use this only
    for a desktop whose cable is always plugged in and whose driver does not log the failure.

.PARAMETER SkipPowerSettings
    Install the watchdog only; leave the adapter's power settings alone.

.PARAMETER DryRun
    Show what would be changed without changing anything.

.PARAMETER Force
    Skip the confirmation prompt.

.PARAMETER Uninstall
    Remove the watchdog task and restore the adapter settings that were changed.

.EXAMPLE
    .\src\Fix_NicBootFailure.ps1 -Diagnose

.EXAMPLE
    .\src\Fix_NicBootFailure.ps1 -DryRun

.EXAMPLE
    .\src\Fix_NicBootFailure.ps1 -AdapterName Ethernet -Force

.EXAMPLE
    .\src\Fix_NicBootFailure.ps1 -Uninstall

.NOTES
    Author: Ahsen Baig
    Repository: Windows-Fixes
    The watchdog hides the symptom. Root-cause fixes worth trying too: a newer driver from the
    chipset vendor, a BIOS/UEFI update, and fixing failed resumes from sleep (every failed resume
    becomes a cold boot, which is when the adapter fails).
#>
[CmdletBinding()]
param(
    [switch]$Diagnose,
    [string[]]$AdapterName,
    [ValidateRange(1, 365)]
    [int]$Days = 30,
    [switch]$TreatDisconnectedAsFailure,
    [switch]$SkipPowerSettings,
    [switch]$DryRun,
    [switch]$Force,
    [switch]$Uninstall
)

function Write-Info($msg)    { Write-Information "[INFO]  $msg" -InformationAction Continue }
function Write-Success($msg) { Write-Information "[OK]    $msg" -InformationAction Continue }

$TaskName    = 'NIC Boot Watchdog'
$WatchdogDir = Join-Path $env:ProgramData 'WindowsFixes\NicWatchdog'
$ConfigPath  = Join-Path $WatchdogDir 'config.json'
$HelperPath  = Join-Path $PSScriptRoot 'helpers\NicWatchdog.ps1'

# Advanced-property keywords (vendor specific and standard) that turn on PHY/link power saving.
# Each is set to 0 only if the driver exposes it and accepts 0.
$PowerSavingKeywords = @(
    '*EEE'                     # standard: Energy-Efficient Ethernet
    'EEELinkAdvertisement'     # Intel: Energy Efficient Ethernet
    'ReduceSpeedOnPowerDown'   # Intel: Reduce Speed On Power Down
    'SipsEnabled'              # Intel: System Idle Power Saver
    'ULPMode'                  # Intel: Ultra Low Power mode
    'AdvancedEEE'              # Realtek: Advanced EEE
    'EnableGreenEthernet'      # Realtek: Green Ethernet
    'PowerSavingMode'          # Realtek: Power Saving Mode
    'GigaLite'                 # Realtek: Gigabit Lite
    'AutoDisableGigabit'       # Realtek: Auto Disable Gigabit
    'AutoPowerSaveModeEnabled' # Killer / Qualcomm: auto power save
    '*SelectiveSuspend'        # standard: USB adapters
)

function Test-IsAdmin {
    ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-AdapterService([string]$InstanceId) {
    try {
        (Get-PnpDeviceProperty -InstanceId $InstanceId -KeyName DEVPKEY_Device_Service -ErrorAction Stop).Data
    } catch { $null }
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

function Get-AdapterClassKey([string]$InterfaceGuid) {
    # The adapter's driver key under the Network class, where PnPCapabilities lives.
    $class = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e972-e325-11ce-bfc1-08002be10318}'
    Get-ChildItem $class -ErrorAction SilentlyContinue | Where-Object {
        (Get-ItemProperty $_.PSPath -Name NetCfgInstanceId -ErrorAction SilentlyContinue).NetCfgInstanceId -eq $InterfaceGuid
    } | Select-Object -First 1 -ExpandProperty PSPath
}

function Get-AdapterReport {
    # One row per physical adapter with failure evidence over the last $Days days.
    [CmdletBinding()]
    param([int]$LookbackDays)

    $start = (Get-Date).AddDays(-$LookbackDays)
    $pnp411 = @(Get-SystemEvent -Filter @{
        LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-PnP'; Id = 411; StartTime = $start
    } -ErrorAction SilentlyContinue)
    $boots = @(Get-SystemEvent -Filter @{
        LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-General'; Id = 12; StartTime = $start
    } -ErrorAction SilentlyContinue).Count

    foreach ($nic in (Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Sort-Object Name)) {
        $service = Get-AdapterService $nic.PnPDeviceID
        $driverErrors = @()
        if ($service) {
            $driverErrors = @(Get-SystemEvent -Filter @{
                LogName = 'System'; ProviderName = $service; Level = 1, 2; StartTime = $start
            } -ErrorAction SilentlyContinue)
        }
        $pnpFailures = @($pnp411 | Where-Object {
            ($_.Properties | ForEach-Object { "$($_.Value)" }) -contains $nic.PnPDeviceID
        })
        $pnpStatus = "$((Get-PnpDevice -InstanceId $nic.PnPDeviceID -ErrorAction SilentlyContinue).Status)"
        $topIds = ($driverErrors | Group-Object Id | Sort-Object Count -Descending |
            ForEach-Object { "$($_.Name) x$($_.Count)" }) -join ', '
        $last = @($driverErrors) + @($pnpFailures) | Sort-Object TimeCreated -Descending | Select-Object -First 1

        [PSCustomObject]@{
            Name                 = $nic.Name
            InterfaceDescription = $nic.InterfaceDescription
            Status               = "$($nic.Status)"
            PnpStatus            = $pnpStatus
            DriverVersion        = $nic.DriverVersion
            DriverDate           = $nic.DriverDate
            Service              = $service
            DriverErrors         = $driverErrors.Count
            DriverErrorIds       = $topIds
            PnpStartFailures     = $pnpFailures.Count
            LastFailure          = if ($last) { $last.TimeCreated } else { $null }
            BootsInPeriod        = $boots
            FailureEvidence      = ($driverErrors.Count + $pnpFailures.Count + [int]($pnpStatus -eq 'Error')) -gt 0
            PnPDeviceID          = $nic.PnPDeviceID
            InterfaceGuid        = "$($nic.InterfaceGuid)"
        }
    }
}

function Read-WatchdogConfig {
    if (Test-Path $ConfigPath) { return Get-Content $ConfigPath -Raw | ConvertFrom-Json }
    $null
}

# --- Diagnose (read-only, no admin needed) ---------------------------------------
if ($Diagnose) {
    $report = @(Get-AdapterReport -LookbackDays $Days)
    if (-not $report) { Write-Info 'No physical network adapters found.'; return }
    $table = $report | Format-List Name, InterfaceDescription, Status, PnpStatus, DriverVersion, DriverDate,
        Service, DriverErrors, DriverErrorIds, PnpStartFailures, LastFailure, BootsInPeriod, FailureEvidence |
        Out-String
    Write-Information $table -InformationAction Continue

    $unexpected = @(Get-SystemEvent -Filter @{
        LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = 41; StartTime = (Get-Date).AddDays(-$Days)
    } -ErrorAction SilentlyContinue).Count
    Write-Info "Unexpected shutdowns / failed resumes (Kernel-Power 41) in the last $Days days: $unexpected"
    if ($unexpected -gt 0) {
        Write-Info '  Each one ends in a cold boot, which is when adapters most often fail to start.'
    }
    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    Write-Info ("Watchdog task installed: {0}" -f [bool]$task)
    $affected = @($report | Where-Object FailureEvidence)
    if ($affected) {
        Write-Info "Adapters with start failures: $(($affected.Name) -join ', '). Run this script without -Diagnose (as Administrator) to fix."
    } else {
        Write-Info "No adapter start failures found in the last $Days days."
    }
    return
}

if (-not (Test-IsAdmin)) {
    Write-Error 'This script must be run as Administrator (or use -Diagnose for a read-only report).'
    exit 1
}

# --- Uninstall -------------------------------------------------------------------
if ($Uninstall) {
    $cfg = Read-WatchdogConfig
    if ($DryRun) {
        Write-Info "Would remove task '$TaskName' and $WatchdogDir"
        foreach ($a in @($cfg.Adapters)) { if ($a) { Write-Info "Would restore saved settings on $($a.Name)" } }
        return
    }
    foreach ($a in @($cfg.Adapters)) {
        if (-not $a) { continue }
        $nic = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object PnPDeviceID -eq $a.PnPDeviceID
        if (-not $nic) { Write-Warning "Adapter $($a.Name) not found - settings not restored"; continue }
        if ($a.Original.Advanced) {
            foreach ($p in $a.Original.Advanced.PSObject.Properties) {
                try {
                    Set-NetAdapterAdvancedProperty -Name $nic.Name -RegistryKeyword $p.Name -RegistryValue $p.Value -NoRestart -ErrorAction Stop
                    Write-Success "Restored $($p.Name) = $($p.Value) on $($nic.Name)"
                } catch { Write-Warning "Could not restore $($p.Name) on $($nic.Name): $_" }
            }
        }
        $orig = $a.Original.PnPCapabilities
        $key  = Get-AdapterClassKey "$($nic.InterfaceGuid)"
        if ($null -ne $orig -and $key) {
            if ("$orig" -eq 'absent') {
                Remove-ItemProperty -Path $key -Name PnPCapabilities -ErrorAction SilentlyContinue
            } else {
                Set-ItemProperty -Path $key -Name PnPCapabilities -Value ([int]$orig) -Type DWord
            }
            Write-Success "Restored PnPCapabilities ($orig) on $($nic.Name)"
        }
    }
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
    Remove-Item $WatchdogDir -Recurse -Force -ErrorAction SilentlyContinue
    Write-Success 'Watchdog removed. Restart the adapter or reboot for restored settings to take effect.'
    return
}

# --- Pick adapters -----------------------------------------------------------------
$report = @(Get-AdapterReport -LookbackDays $Days)
if ($AdapterName) {
    $targets = @($report | Where-Object { $AdapterName -contains $_.Name })
    $missing = @($AdapterName | Where-Object { $report.Name -notcontains $_ })
    if ($missing) { Write-Error "Physical adapter(s) not found: $($missing -join ', '). See Get-NetAdapter -Physical."; exit 1 }
} else {
    $targets = @($report | Where-Object FailureEvidence)
    if (-not $targets) {
        Write-Info "No network adapter start failures found in the last $Days days - nothing to do."
        Write-Info 'Use -Diagnose for details, or -AdapterName <name> to install the watchdog anyway.'
        return
    }
}

foreach ($t in $targets) {
    Write-Info ("Adapter: {0} - {1} (driver {2}, service {3}): {4} driver error(s), {5} PnP start failure(s), {6} boot(s) in {7} days" -f
        $t.Name, $t.InterfaceDescription, $t.DriverVersion, $t.Service, $t.DriverErrors, $t.PnpStartFailures, $t.BootsInPeriod, $Days)
}

# Work out the power-setting changes per adapter.
$plan = foreach ($t in $targets) {
    $changes = [ordered]@{}
    if (-not $SkipPowerSettings) {
        $props = @(Get-NetAdapterAdvancedProperty -Name $t.Name -AllProperties -ErrorAction SilentlyContinue)
        foreach ($kw in $PowerSavingKeywords) {
            $p = $props | Where-Object RegistryKeyword -eq $kw | Select-Object -First 1
            if (-not $p) { continue }
            $current = "$(@($p.RegistryValue)[0])"
            $valid = @($p.ValidRegistryValues)
            if ($current -ne '0' -and ($valid.Count -eq 0 -or $valid -contains '0')) {
                $changes[$kw] = $current
            }
        }
    }
    # PnPCapabilities = 24 unticks "Allow the computer to turn off this device to save power".
    $key = if ($SkipPowerSettings) { $null } else { Get-AdapterClassKey $t.InterfaceGuid }
    $cap = if ($key) { (Get-ItemProperty $key -Name PnPCapabilities -ErrorAction SilentlyContinue).PnPCapabilities } else { $null }
    [PSCustomObject]@{
        Target   = $t
        Advanced = $changes          # keyword -> original value
        ClassKey = $key
        CapNow   = if ($null -eq $cap) { 'absent' } else { "$cap" }
        CapSet   = [bool]$key -and "$cap" -ne '24'
    }
}

if ($DryRun) {
    foreach ($p in $plan) {
        foreach ($k in $p.Advanced.Keys) { Write-Info "Would set $k = 0 on $($p.Target.Name) (now $($p.Advanced[$k]))" }
        if ($p.CapSet) { Write-Info "Would set PnPCapabilities = 24 on $($p.Target.Name) (now $($p.CapNow)) - stops Windows powering it off" }
    }
    Write-Info "Would install scheduled task '$TaskName' (startup, resume from sleep, driver errors)"
    Write-Info "Would restart adapter(s): $(($targets.Name) -join ', ')"
    return
}

if (-not $Force) {
    $answer = Read-Host "Apply power settings, install '$TaskName' and restart $(($targets.Name) -join ', ')? (Y/N)"
    if ($answer -notmatch '^[Yy]') { Write-Info 'Cancelled.'; return }
}

if (-not (Test-Path $HelperPath)) { Write-Error "Watchdog helper not found: $HelperPath"; exit 1 }
New-Item -ItemType Directory -Force $WatchdogDir | Out-Null
$existing = Read-WatchdogConfig

# --- 1. Power-saving settings (originals kept from a previous install if present) ---
$cfgAdapters = foreach ($p in $plan) {
    $t = $p.Target
    $prev = @($existing.Adapters) | Where-Object { $_ -and $_.PnPDeviceID -eq $t.PnPDeviceID } | Select-Object -First 1
    $origAdv = [ordered]@{}
    if ($prev -and $prev.Original.Advanced) {
        foreach ($op in $prev.Original.Advanced.PSObject.Properties) { $origAdv[$op.Name] = $op.Value }
    }
    $origCap = if ($prev -and $null -ne $prev.Original.PnPCapabilities) { $prev.Original.PnPCapabilities } else { $null }

    foreach ($k in $p.Advanced.Keys) {
        try {
            Set-NetAdapterAdvancedProperty -Name $t.Name -RegistryKeyword $k -RegistryValue '0' -NoRestart -ErrorAction Stop
            if (-not $origAdv.Contains($k)) { $origAdv[$k] = $p.Advanced[$k] }
            Write-Success "Set $k = 0 on $($t.Name)"
        } catch { Write-Warning "Could not set $k on $($t.Name): $_" }
    }
    if ($p.CapSet) {
        try {
            Set-ItemProperty -Path $p.ClassKey -Name PnPCapabilities -Value 24 -Type DWord -ErrorAction Stop
            if ($null -eq $origCap) { $origCap = $p.CapNow }
            Write-Success "Set PnPCapabilities = 24 on $($t.Name) (Windows will no longer power it off)"
        } catch { Write-Warning "Could not set PnPCapabilities on $($t.Name): $_" }
    }

    [ordered]@{
        Name                 = $t.Name
        InterfaceDescription = $t.InterfaceDescription
        PnPDeviceID          = $t.PnPDeviceID
        Service              = $t.Service
        Original             = [ordered]@{ Advanced = $origAdv; PnPCapabilities = $origCap }
    }
}

# Keep adapters from an earlier install that are not targeted this time.
$kept = @(@($existing.Adapters) | Where-Object { $_ -and ($targets.PnPDeviceID -notcontains $_.PnPDeviceID) })
$config = [ordered]@{
    Version             = 1
    TreatNotUpAsFailure = [bool]$TreatDisconnectedAsFailure
    MaxResets           = 3
    InitialDelaySeconds = 20
    Adapters            = @($kept) + @($cfgAdapters)
}
$config | ConvertTo-Json -Depth 6 | Set-Content -Path $ConfigPath -Encoding UTF8
Copy-Item $HelperPath (Join-Path $WatchdogDir 'watchdog.ps1') -Force
Write-Success "Wrote $WatchdogDir\watchdog.ps1 and config.json"

# --- 2. Scheduled task -----------------------------------------------------------------
$services = @($config.Adapters | ForEach-Object { $_.Service } | Where-Object { $_ } | Sort-Object -Unique)
$selects = @($services | ForEach-Object {
    "<Select Path=`"System`">*[System[Provider[@Name='$_'] and (Level=1 or Level=2)]]</Select>"
})
$selects += "<Select Path=`"System`">*[System[Provider[@Name='Microsoft-Windows-Kernel-PnP'] and EventID=411]]</Select>"
$selects += "<Select Path=`"System`">*[System[Provider[@Name='Microsoft-Windows-Power-Troubleshooter'] and EventID=1]]</Select>"

$cls = Get-CimClass -ClassName MSFT_TaskEventTrigger -Namespace Root/Microsoft/Windows/TaskScheduler
$evt = New-CimInstance -CimClass $cls -ClientOnly
$evt.Enabled      = $true
$evt.Subscription = "<QueryList><Query Id=`"0`" Path=`"System`">$($selects -join '')</Query></QueryList>"

$action    = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$WatchdogDir\watchdog.ps1`" -ConfigPath `"$ConfigPath`""
$startup   = New-ScheduledTaskTrigger -AtStartup
$principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
$settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 10)

Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger @($startup, $evt) `
    -Principal $principal -Settings $settings -Force `
    -Description 'Windows-Fixes: resets network adapters that fail to start after boot or sleep.' | Out-Null
Write-Success "Installed scheduled task '$TaskName'"

Write-Info 'Restarting adapter(s) to apply settings (network drops for a few seconds)...'
foreach ($t in $targets) { Restart-NetAdapter -Name $t.Name -Confirm:$false }
Write-Success "Done. Watchdog log: $WatchdogDir\watchdog.log"
