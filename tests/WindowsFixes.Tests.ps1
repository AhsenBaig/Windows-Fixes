#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
# Pester shares variables between BeforeDiscovery/BeforeAll and It blocks, which the analyzer cannot see.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '')]
param()

BeforeDiscovery {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $allScripts = Get-ChildItem -Path $repoRoot -Include *.ps1, *.psm1, *.psd1 -Recurse |
        Where-Object FullName -notmatch '\\(\.git|dist)\\' |
        ForEach-Object { @{ Path = $_.FullName; Name = $_.FullName.Substring($repoRoot.Length + 1) } }
    $fixScripts = Get-ChildItem -Path (Join-Path $repoRoot 'src') -Filter 'Fix_*.ps1' |
        ForEach-Object { @{ Path = $_.FullName; Name = $_.BaseName } }
}

BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
}

Describe 'All PowerShell files' {
    It '<Name> parses without errors' -TestCases $allScripts {
        param($Path)
        $errors = $null
        [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$errors) | Out-Null
        $errors | Should -BeNullOrEmpty
    }
}

Describe 'Fix scripts' {
    It '<Name> has a .SYNOPSIS' -TestCases $fixScripts {
        param($Path)
        (Get-Content $Path -Raw) | Should -Match '\.SYNOPSIS\s+\S'
    }

    It '<Name> has a matching Invoke- wrapper in the module' -TestCases $fixScripts {
        param($Name)
        $fn = 'Invoke-Fix' + ($Name -replace '^Fix_', '' -replace '_', '')
        (Get-Content (Join-Path $repoRoot 'WindowsFixes.psm1') -Raw) | Should -Match "function $fn\b"
    }
}

Describe 'WindowsFixes module' {
    BeforeAll {
        $manifestPath = Join-Path $repoRoot 'WindowsFixes.psd1'
        $manifest = Test-ModuleManifest -Path $manifestPath -ErrorAction Stop
        Import-Module $manifestPath -Force -ErrorAction Stop
    }
    AfterAll { Remove-Module WindowsFixes -ErrorAction SilentlyContinue }

    It 'has a valid manifest' {
        $manifest.Version | Should -Not -BeNullOrEmpty
    }

    It 'exports exactly the functions listed in the manifest' {
        $exported = (Get-Command -Module WindowsFixes).Name | Sort-Object
        $exported | Should -Be (@($manifest.ExportedFunctions.Keys) | Sort-Object)
    }

    It 'Get-AvailableFix lists every src\Fix_*.ps1 script' {
        $expected = (Get-ChildItem (Join-Path $repoRoot 'src') -Filter 'Fix_*.ps1').BaseName | Sort-Object
        (Get-AvailableFix).Name | Sort-Object | Should -Be $expected
    }
}

Describe 'NIC watchdog decision logic' {
    BeforeAll {
        . (Join-Path $repoRoot 'src\helpers\NicWatchdog.ps1')
    }

    It 'treats an unregistered event provider as no events instead of throwing' {
        { Get-SystemEvent -Filter @{ LogName = 'System'; ProviderName = 'no-such-driver-svc'; Level = 1, 2 } -MaxEvents 1 } |
            Should -Not -Throw
        @(Get-SystemEvent -Filter @{ LogName = 'System'; ProviderName = 'no-such-driver-svc' }).Count | Should -Be 0
    }
    It 'leaves a healthy adapter alone' {
        Get-NicResetDecision -AdapterStatus 'Up' -PnpStatus 'OK' -FailureLogged $true -TreatNotUpAsFailure $true |
            Should -Be 'Healthy'
    }
    It 'does not reset a disconnected adapter without evidence (unplugged cable)' {
        Get-NicResetDecision -AdapterStatus 'Disconnected' -PnpStatus 'OK' -FailureLogged $false -TreatNotUpAsFailure $false |
            Should -Be 'Ignore'
    }
    It 'resets when the driver logged a start failure' {
        Get-NicResetDecision -AdapterStatus 'Disconnected' -PnpStatus 'OK' -FailureLogged $true -TreatNotUpAsFailure $false |
            Should -Be 'Reset'
    }
    It 'resets when the PnP device is in an error state' {
        Get-NicResetDecision -AdapterStatus 'Not Present' -PnpStatus 'Error' -FailureLogged $false -TreatNotUpAsFailure $false |
            Should -Be 'Reset'
    }
    It 'resets a not-Up adapter when TreatNotUpAsFailure is set' {
        Get-NicResetDecision -AdapterStatus 'Disconnected' -PnpStatus 'OK' -FailureLogged $false -TreatNotUpAsFailure $true |
            Should -Be 'Reset'
    }
    It 'never touches an adapter the user disabled' {
        Get-NicResetDecision -AdapterStatus 'Disabled' -PnpStatus 'OK' -FailureLogged $true -TreatNotUpAsFailure $true |
            Should -Be 'Ignore'
    }
    It 'keeps retrying after the first reset' {
        Get-NicResetDecision -AdapterStatus 'Disconnected' -PnpStatus 'OK' -FailureLogged $false -TreatNotUpAsFailure $false -Attempt 2 |
            Should -Be 'Reset'
    }
    It 're-enables an adapter left disabled by a failed reset' {
        Get-NicResetDecision -AdapterStatus 'Disabled' -PnpStatus 'OK' -FailureLogged $false -TreatNotUpAsFailure $false -Attempt 2 |
            Should -Be 'Reset'
    }
}

Describe 'NIC watchdog as run by Task Scheduler' {
    It 'runs via powershell.exe -File with no arguments and writes its log' {
        $dir = Join-Path ([IO.Path]::GetTempPath()) ("nicwd-" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory $dir | Out-Null
        try {
            Copy-Item (Join-Path $repoRoot 'src\helpers\NicWatchdog.ps1') (Join-Path $dir 'watchdog.ps1')
            $cfg = @{ Version = 1; MaxResets = 3; InitialDelaySeconds = 0; Adapters = @(
                @{ Name = 'Ghost'; InterfaceDescription = 'test'; PnPDeviceID = 'PCI\VEN_FFFF&DEV_FFFF\0'; Service = '' }) }
            $cfg | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $dir 'config.json')
            & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $dir 'watchdog.ps1') | Out-Null
            $LASTEXITCODE | Should -Be 0
            Get-Content (Join-Path $dir 'watchdog.log') -Raw | Should -Match 'Ghost .* device not present'
        } finally {
            Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

Describe 'Fix_NicBootFailure.ps1' {
    It '-Diagnose runs read-only without errors' {
        { & (Join-Path $repoRoot 'src\Fix_NicBootFailure.ps1') -Diagnose -Days 7 6>$null } | Should -Not -Throw
    }
}

Describe 'Sleep analysis logic' {
    BeforeAll {
        . (Join-Path $repoRoot 'src\helpers\SleepAnalysis.ps1')
        function Get-TestEvidence([hashtable]$Override) {
            $base = @{ Boots = 20; FailedResumes = 0; ResumeBugchecks = 0; SuccessfulResumes = 10; ErrorDevices = @()
                       HypervisorPresent = $false; HvciRunning = $false; BiosAgeYears = 1; AvailableStates = 'Standby (S3)' }
            foreach ($k in $Override.Keys) { $base[$k] = $Override[$k] }
            [PSCustomObject]$base
        }
    }

    It 'maps SleepInProgress values to sleep states' {
        ConvertTo-SleepStateName 4 | Should -Be 'S3 (sleep)'
        ConvertTo-SleepStateName 5 | Should -Be 'S4 (hibernate)'
        ConvertTo-SleepStateName 0 | Should -Be 'None'
    }
    It 'reports healthy sleep when nothing failed' {
        $r = Get-SleepRecommendation -Evidence (Get-TestEvidence @{})
        $r.Count | Should -Be 1
        $r[0] | Should -Match 'healthy'
    }
    It 'computes the failure rate' {
        $r = Get-SleepRecommendation -Evidence (Get-TestEvidence @{ FailedResumes = 19; SuccessfulResumes = 1 })
        $r[0] | Should -Match '19 failed vs 1 successful.*95%'
    }
    It 'names devices in an error state' {
        $dev = [PSCustomObject]@{ FriendlyName = 'Thunderbolt Controller'; Class = 'System' }
        $r = Get-SleepRecommendation -Evidence (Get-TestEvidence @{ FailedResumes = 3; ErrorDevices = @($dev) })
        ($r -join "`n") | Should -Match 'Thunderbolt Controller'
    }
    It 'flags crashes, the hypervisor and an old BIOS' {
        $r = (Get-SleepRecommendation -Evidence (Get-TestEvidence @{ FailedResumes = 3; ResumeBugchecks = 2; HypervisorPresent = $true; HvciRunning = $true; BiosAgeYears = 14 })) -join "`n"
        $r | Should -Match 'bugcheck'
        $r | Should -Match 'hypervisorlaunchtype off'
        $r | Should -Match 'HVCI on'
        $r | Should -Match '14 years old'
    }
}

Describe 'Fix_SleepResumeFailure.ps1' {
    It 'report mode runs read-only without errors' {
        { & (Join-Path $repoRoot 'src\Fix_SleepResumeFailure.ps1') -Days 7 6>$null } | Should -Not -Throw
    }
}

Describe 'Distribution files' {
    It 'WindowsFixes.cmd launches Run-AllFixes.ps1' {
        Get-Content (Join-Path $repoRoot 'WindowsFixes.cmd') -Raw | Should -Match 'Run-AllFixes\.ps1'
    }
    It 'install.ps1 downloads from this repository' {
        Get-Content (Join-Path $repoRoot 'install.ps1') -Raw | Should -Match "AhsenBaig/Windows-Fixes"
    }
}
