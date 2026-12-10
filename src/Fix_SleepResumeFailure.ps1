<#
.SYNOPSIS
    PC does not wake from sleep (reboots or stays dead) - diagnose causes, disable failed devices, or turn off sleep

.DESCRIPTION
    Symptom: you put the PC to sleep, and when you press a key or the power button it boots from
    scratch instead of resuming (open apps are gone), or it never wakes. The System log then shows
    Kernel-Power Event 41 with "SleepInProgress" set: the PC lost power or reset while asleep.

    Run without switches for a read-only report:
      - failed vs successful resumes, and crashes during sleep/resume
      - sleep states the firmware supports
      - devices in an error state (a common cause: add-in cards, especially ones the board does
        not officially support)
      - hypervisor / Memory Integrity status, devices allowed to wake the PC, BIOS age
      - recommendations, most likely first

    Optional changes (each saved and reversible with -Undo):
      -DisableFailedDevices  disables PCI/USB devices that are in an error state, to test whether
                             one of them is breaking resume
      -DisableSleep          sets the sleep timeout to Never (AC and battery), as a last resort

.PARAMETER Days
    How far back to look in the event log. Default 30.

.PARAMETER DisableFailedDevices
    Disable devices that are in an error state (asks first unless -Force).

.PARAMETER DisableSleep
    Set the sleep timeout to Never (asks first unless -Force).

.PARAMETER Undo
    Re-enable devices and restore sleep timeouts changed by this script.

.PARAMETER DryRun
    Show what would be changed without changing anything.

.PARAMETER Force
    Skip confirmation prompts. On its own it only produces the report.

.EXAMPLE
    .\src\Fix_SleepResumeFailure.ps1

.EXAMPLE
    .\src\Fix_SleepResumeFailure.ps1 -DisableFailedDevices -DryRun

.EXAMPLE
    .\src\Fix_SleepResumeFailure.ps1 -Undo

.NOTES
    Author: Ahsen Baig
    Repository: Windows-Fixes
#>
[CmdletBinding()]
param(
    [ValidateRange(1, 365)]
    [int]$Days = 30,
    [switch]$DisableFailedDevices,
    [switch]$DisableSleep,
    [switch]$Undo,
    [switch]$DryRun,
    [switch]$Force
)

function Write-Info($msg)    { Write-Information "[INFO]  $msg" -InformationAction Continue }
function Write-Success($msg) { Write-Information "[OK]    $msg" -InformationAction Continue }

. (Join-Path $PSScriptRoot 'helpers\SleepAnalysis.ps1')

$StateDir  = Join-Path $env:ProgramData 'WindowsFixes\SleepResume'
$StatePath = Join-Path $StateDir 'state.json'

function Test-IsAdmin {
    ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-SystemEvent {
    # Get-WinEvent throws on "no events" / unknown providers; treat both as empty.
    [CmdletBinding()]
    param([Parameter(Mandatory)] [hashtable]$Filter)
    try { @(Get-WinEvent -FilterHashtable $Filter -ErrorAction Stop) } catch { @() }
}

function Get-ErrorDevice {
    # Hardware devices (PCI / USB / ACPI) in an error state, excluding ones that are just disabled.
    Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue | Where-Object {
        $_.Status -eq 'Error' -and $_.InstanceId -match '^(PCI|USB|ACPI)\\' -and "$($_.Problem)" -ne 'CM_PROB_DISABLED'
    }
}

function Get-StandbyTimeout {
    # Current sleep timeout in seconds for AC and DC, from the active power plan.
    $out = powercfg /query SCHEME_CURRENT SUB_SLEEP STANDBYIDLE 2>$null | Out-String
    $ac = [regex]::Match($out, 'Current AC Power Setting Index:\s*0x([0-9a-fA-F]+)')
    $dc = [regex]::Match($out, 'Current DC Power Setting Index:\s*0x([0-9a-fA-F]+)')
    [PSCustomObject]@{
        AC = if ($ac.Success) { [Convert]::ToInt32($ac.Groups[1].Value, 16) } else { $null }
        DC = if ($dc.Success) { [Convert]::ToInt32($dc.Groups[1].Value, 16) } else { $null }
    }
}

function Read-State {
    if (Test-Path $StatePath) { return Get-Content $StatePath -Raw | ConvertFrom-Json }
    $null
}

# --- Undo --------------------------------------------------------------------------
if ($Undo) {
    if (-not (Test-IsAdmin)) { Write-Error 'Run as Administrator to undo changes.'; exit 1 }
    $state = Read-State
    if (-not $state) { Write-Info 'Nothing to undo.'; return }
    foreach ($id in @($state.DisabledDevices)) {
        if (-not $id) { continue }
        if ($DryRun) { Write-Info "Would re-enable $id"; continue }
        try { Enable-PnpDevice -InstanceId $id -Confirm:$false -ErrorAction Stop; Write-Success "Re-enabled $id" }
        catch { Write-Warning "Could not re-enable $id : $_" }
    }
    if ($state.StandbyTimeout) {
        $ac = $state.StandbyTimeout.AC; $dc = $state.StandbyTimeout.DC
        if ($DryRun) { Write-Info "Would restore sleep timeout AC=$ac s, DC=$dc s" }
        else {
            if ($null -ne $ac) { powercfg /setacvalueindex SCHEME_CURRENT SUB_SLEEP STANDBYIDLE $ac }
            if ($null -ne $dc) { powercfg /setdcvalueindex SCHEME_CURRENT SUB_SLEEP STANDBYIDLE $dc }
            powercfg /setactive SCHEME_CURRENT
            Write-Success "Restored sleep timeout AC=$ac s, DC=$dc s"
        }
    }
    if (-not $DryRun) { Remove-Item $StateDir -Recurse -Force -ErrorAction SilentlyContinue }
    return
}

# --- Collect evidence (read-only) -----------------------------------------------------
$start = (Get-Date).AddDays(-$Days)
$boots = (Get-SystemEvent @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-General'; Id = 12; StartTime = $start }).Count
$okResumes = (Get-SystemEvent @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Power-Troubleshooter'; Id = 1; StartTime = $start }).Count
$k41 = foreach ($e in (Get-SystemEvent @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = 41; StartTime = $start })) {
    $d = @{}
    ([xml]$e.ToXml()).Event.EventData.Data | ForEach-Object { $d[$_.Name] = $_.'#text' }
    [PSCustomObject]@{
        Time        = $e.TimeCreated
        Sleep       = [int]$d['SleepInProgress']
        Bugcheck    = [int64]$d['BugcheckCode']
        PowerButton = [int64]$d['PowerButtonTimestamp'] -ne 0
    }
}
$failed     = @($k41 | Where-Object { $_.Sleep -ne 0 })
$bugchecks  = @($failed | Where-Object { $_.Bugcheck -ne 0 })
$errorDevs  = @(Get-ErrorDevice)
$cs         = Get-CimInstance Win32_ComputerSystem
$bios       = Get-CimInstance Win32_BIOS
$hvci       = $false
try {
    $dg = Get-CimInstance -Namespace root\Microsoft\Windows\DeviceGuard -ClassName Win32_DeviceGuard -ErrorAction Stop
    $hvci = @($dg.SecurityServicesRunning) -contains 2
} catch { Write-Verbose "Device Guard status unavailable: $_" }
$states  = (powercfg /a 2>$null | Out-String)
$avail   = ($states -split 'not available')[0]
$armed   = @(powercfg /devicequery wake_armed 2>$null | Where-Object { $_ -and $_ -ne 'NONE' })
$biosAge = if ($bios.ReleaseDate) { [int][math]::Floor(((Get-Date) - $bios.ReleaseDate).TotalDays / 365) } else { 0 }

$evidence = [PSCustomObject]@{
    Boots             = $boots
    FailedResumes     = $failed.Count
    ResumeBugchecks   = $bugchecks.Count
    SuccessfulResumes = $okResumes
    ErrorDevices      = $errorDevs
    HypervisorPresent = [bool]$cs.HypervisorPresent
    HvciRunning       = $hvci
    BiosAgeYears      = $biosAge
    AvailableStates   = $avail
}

# --- Report --------------------------------------------------------------------------
Write-Info "Computer: $($cs.Manufacturer) $($cs.Model) - BIOS $("$($bios.SMBIOSBIOSVersion)".Trim()) ($(if ($bios.ReleaseDate) { $bios.ReleaseDate.ToString('yyyy-MM-dd') }))"
Write-Info ("Sleep states available: {0}" -f ((($avail -split "`r?`n") | Where-Object { $_ -match '^\s+\S' -and $_ -notmatch 'following' } | ForEach-Object { $_.Trim() }) -join ', '))
Write-Info "Last $Days days: $boots boot(s), $okResumes successful resume(s), $($failed.Count) failed resume(s), $($bugchecks.Count) crash(es) during sleep/resume"
foreach ($f in ($failed | Sort-Object Time -Descending | Select-Object -First 5)) {
    Write-Info ("  {0:yyyy-MM-dd HH:mm}  died during {1}{2}" -f $f.Time, (ConvertTo-SleepStateName $f.Sleep),
        $(if ($f.Bugcheck) { (' - bugcheck 0x{0:X}' -f $f.Bugcheck) } else { '' }))
}
if ($errorDevs) {
    Write-Info 'Devices in an error state:'
    foreach ($d in $errorDevs) { Write-Info "  $($d.FriendlyName) [$($d.Problem)] $($d.InstanceId)" }
}
$disabledHw = @(Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue | Where-Object {
    "$($_.Problem)" -eq 'CM_PROB_DISABLED' -and $_.InstanceId -match '^(PCI|USB)\\' })
if ($disabledHw) {
    Write-Info 'Disabled hardware (still powered and still part of sleep at the firmware level; remove the card to rule it out):'
    foreach ($d in $disabledHw) { Write-Info "  $($d.FriendlyName) $($d.InstanceId)" }
}
Write-Info "Hypervisor running: $($evidence.HypervisorPresent); Memory Integrity (HVCI): $hvci"
Write-Info "Devices allowed to wake the PC: $(if ($armed) { $armed -join ', ' } else { 'none' })"

Write-Information "`nRecommendations:" -InformationAction Continue
$i = 0
foreach ($rec in (Get-SleepRecommendation -Evidence $evidence)) { $i++; Write-Information "  $i. $rec" -InformationAction Continue }
Write-Information '' -InformationAction Continue

if (-not ($DisableFailedDevices -or $DisableSleep)) { return }

# --- Optional changes ------------------------------------------------------------------
if (-not (Test-IsAdmin)) { Write-Error 'Run as Administrator to make changes.'; exit 1 }

$plan = @()
if ($DisableFailedDevices) {
    if (-not $errorDevs) { Write-Info 'No devices in an error state - nothing to disable.' }
    foreach ($d in $errorDevs) { $plan += "Disable device: $($d.FriendlyName) ($($d.InstanceId))" }
}
$timeout = Get-StandbyTimeout
if ($DisableSleep) {
    if ($timeout.AC -eq 0 -and $timeout.DC -eq 0) { Write-Info 'Sleep timeout is already Never.' }
    else { $plan += "Set sleep timeout to Never (now AC=$($timeout.AC) s, DC=$($timeout.DC) s)" }
}
if (-not $plan) { return }

if ($DryRun) { $plan | ForEach-Object { Write-Info "Would: $_" }; return }
if (-not $Force) {
    $plan | ForEach-Object { Write-Info "Will: $_" }
    $answer = Read-Host 'Apply these changes? They can be undone with -Undo. (Y/N)'
    if ($answer -notmatch '^[Yy]') { Write-Info 'Cancelled.'; return }
}

New-Item -ItemType Directory -Force $StateDir | Out-Null
$state = Read-State
$disabled = [System.Collections.Generic.List[string]]::new()
foreach ($id in @($state.DisabledDevices)) { if ($id) { $disabled.Add($id) } }
$savedTimeout = if ($state -and $state.StandbyTimeout) { $state.StandbyTimeout } else { $null }

if ($DisableFailedDevices) {
    foreach ($d in $errorDevs) {
        try {
            Disable-PnpDevice -InstanceId $d.InstanceId -Confirm:$false -ErrorAction Stop
            if (-not $disabled.Contains($d.InstanceId)) { $disabled.Add($d.InstanceId) }
            Write-Success "Disabled $($d.FriendlyName)"
        } catch { Write-Warning "Could not disable $($d.FriendlyName): $_" }
    }
}
if ($DisableSleep -and -not ($timeout.AC -eq 0 -and $timeout.DC -eq 0)) {
    if (-not $savedTimeout) { $savedTimeout = $timeout }
    powercfg /change standby-timeout-ac 0
    powercfg /change standby-timeout-dc 0
    Write-Success 'Sleep timeout set to Never. You can still choose Sleep from the Start menu.'
}

[ordered]@{ DisabledDevices = @($disabled); StandbyTimeout = $savedTimeout } |
    ConvertTo-Json -Depth 4 | Set-Content $StatePath -Encoding UTF8
Write-Success "Saved what was changed to $StatePath. Undo with: .\src\Fix_SleepResumeFailure.ps1 -Undo"
Write-Info 'Now test: put the PC to sleep for a few minutes and wake it, several times over a few days, then run this report again.'
