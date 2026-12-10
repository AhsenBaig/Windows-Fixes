<#
.SYNOPSIS
    Pure analysis helpers for Fix_SleepResumeFailure.ps1 (dot-sourced; also used by the tests).
#>

function ConvertTo-SleepStateName {
    <#
    .SYNOPSIS
        Maps Kernel-Power 41 "SleepInProgress" (a SYSTEM_POWER_STATE value) to a readable name.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([int]$Value)
    switch ($Value) {
        0 { 'None' }
        2 { 'S1' }
        3 { 'S2' }
        4 { 'S3 (sleep)' }
        5 { 'S4 (hibernate)' }
        6 { 'Shutdown' }
        default { "State $Value" }
    }
}

function Get-SleepRecommendation {
    <#
    .SYNOPSIS
        Turns collected evidence into an ordered list of recommendations.
    .PARAMETER Evidence
        Object with: Boots, FailedResumes, ResumeBugchecks, SuccessfulResumes, ErrorDevices (array of
        objects with FriendlyName/Class), HypervisorPresent, HvciRunning, BiosAgeYears, AvailableStates.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory)] [psobject]$Evidence)

    $r = [System.Collections.Generic.List[string]]::new()
    $e = $Evidence

    if ($e.FailedResumes -eq 0 -and $e.ResumeBugchecks -eq 0) {
        $r.Add('No failed resumes from sleep found in the period - sleep looks healthy.')
        return , $r.ToArray()
    }

    $total = $e.FailedResumes + $e.SuccessfulResumes
    $rate  = if ($total -gt 0) { [math]::Round(100 * $e.FailedResumes / $total) } else { 0 }
    $r.Add("Sleep fails to resume: $($e.FailedResumes) failed vs $($e.SuccessfulResumes) successful resume(s) ($rate% failure). Each failure becomes a cold boot.")

    if ($e.ResumeBugchecks -gt 0) {
        $r.Add("$($e.ResumeBugchecks) failure(s) were crashes (bugcheck) during sleep/resume: a driver is crashing. Check C:\Windows\Minidump with WinDbg or BlueScreenView and update that driver.")
    }

    $devs = @($e.ErrorDevices)
    if ($devs.Count -gt 0) {
        $names = ($devs | ForEach-Object { $_.FriendlyName }) -join '; '
        $r.Add("Devices in an error state can block resume: $names. Test with them disabled (-DisableFailedDevices), and physically remove add-in cards your board does not support (e.g. Thunderbolt cards on boards without a Thunderbolt header).")
    }

    if ($e.HypervisorPresent) {
        $msg = 'The Windows hypervisor is running (Hyper-V / WSL2 / Memory Integrity'
        if ($e.HvciRunning) { $msg += ', HVCI on' }
        $msg += '). On older platforms it can break S3 resume. Test once with: bcdedit /set hypervisorlaunchtype off (reboot; undo with "auto"). This disables WSL2, Docker and Hyper-V VMs while off.'
        $r.Add($msg)
    }

    if ($e.BiosAgeYears -ge 5) {
        $r.Add("The BIOS/UEFI is $($e.BiosAgeYears) years old. Check the PC or motherboard maker's support page for your exact model for a newer version.")
    }

    $r.Add('Update chipset, graphics and storage drivers from the PC or motherboard maker.')
    if ($e.AvailableStates -notmatch 'Hibernate' -and $e.AvailableStates -notmatch 'S0') {
        $r.Add('If nothing helps: avoid sleep (-DisableSleep sets the sleep timeout to Never) and shut down instead.')
    } else {
        $r.Add('If nothing helps: use hibernate instead of sleep, or -DisableSleep to stop automatic sleep.')
    }
    return , $r.ToArray()
}
