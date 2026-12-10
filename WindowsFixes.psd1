@{
    RootModule        = 'WindowsFixes.psm1'
    ModuleVersion     = '1.2.0'   # stamped from the git tag by the Release workflow
    GUID              = '6f3c2a8e-4b7d-4e2a-9c1f-2d5e8b7a9c41'
    Author            = 'Ahsen Baig'
    Copyright         = '(c) Ahsen Baig. MIT License.'
    Description       = 'Automated PowerShell fixes for common Windows Update, DISM and network adapter problems.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        'Invoke-Fix0x800f0915',
        'Invoke-Fix0x80244018',
        'Invoke-FixNicBootFailure',
        'Invoke-FixSleepResumeFailure',
        'Get-AvailableFix'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
    PrivateData       = @{
        PSData = @{
            Tags       = @('Windows', 'Repair', 'WindowsUpdate', 'DISM', 'Network', 'NIC')
            LicenseUri = 'https://github.com/AhsenBaig/Windows-Fixes/blob/main/LICENSE'
            ProjectUri = 'https://github.com/AhsenBaig/Windows-Fixes'
        }
    }
}
