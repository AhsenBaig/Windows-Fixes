# Windows-Fixes

A collection of automated PowerShell scripts to fix common Windows Update, DISM and network adapter problems.

[![PowerShell](https://img.shields.io/badge/PowerShell-5.1%2B-blue.svg)](https://github.com/PowerShell/PowerShell)
[![License](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)
[![CI](https://github.com/AhsenBaig/Windows-Fixes/workflows/PowerShell%20CI/badge.svg)](https://github.com/AhsenBaig/Windows-Fixes/actions)

## ⬇️ For everyone (no coding needed)

**Option A: download and double-click**
1. Go to the [latest release](https://github.com/AhsenBaig/Windows-Fixes/releases/latest) and download
   **WindowsFixes-x.y.z.zip**.
2. Right-click the zip > **Extract All**.
3. Double-click **WindowsFixes.cmd** and click **Yes** when Windows asks for Administrator rights.
4. A menu shows each fix with a short description. Type **Y** for the ones you want.

**Option B: one line in PowerShell**

Open **PowerShell** (Start menu > type *PowerShell* > Enter) and paste:

```powershell
irm https://github.com/AhsenBaig/Windows-Fixes/releases/latest/download/install.ps1 | iex
```

This downloads the latest release to `%LOCALAPPDATA%\WindowsFixes`, checks its SHA-256 checksum,
and opens the same menu. Run it again any time to update.

> Not sure whether the network fix applies to you? It only acts when Windows has logged that an
> adapter failed to start, and it tells you when there is nothing to do. For a read-only report,
> run `.\src\Fix_NicBootFailure.ps1 -Diagnose` from the extracted folder.

## 🚀 Quick Start (PowerShell users)

### Option 1: Run Individual Fix Scripts

```powershell
# Fix DISM error 0x800f0915
.\src\Fix_0x800f0915.ps1

# Fix Windows Update error 0x80244018
.\src\Fix_0x80244018.ps1

# Fix a network adapter (any brand) that fails to start after boot or sleep
.\src\Fix_NicBootFailure.ps1 -Diagnose   # read-only report first
.\src\Fix_NicBootFailure.ps1

# PC reboots instead of waking from sleep - read-only report first
.\src\Fix_SleepResumeFailure.ps1
```

### Option 2: Use the Wrapper Script

```powershell
# Interactive mode - select which fixes to run (default)
.\Run-AllFixes.ps1

# Run all fixes automatically
.\Run-AllFixes.ps1 -All

# Dry-run mode (see what would happen)
.\Run-AllFixes.ps1 -DryRun

# List available fixes
.\Run-AllFixes.ps1 -ListOnly
```

**Note**: The wrapper script uses mutually exclusive modes - you can only use one mode at a time.

### Option 3: Import as PowerShell Module

```powershell
# Import the module
Import-Module .\WindowsFixes.psm1

# Use module functions
Invoke-Fix0x800f0915 -DryRun
Invoke-Fix0x80244018
Invoke-FixNicBootFailure -Diagnose
Invoke-FixSleepResumeFailure
Get-AvailableFix
```

## 📋 Available Fixes

### Fix_0x800f0915.ps1
**DISM Error 0x800f0915 - Component Store Corruption**

Full automated repair workflow with:
- ✅ Logging to timestamped log files
- ✅ Dry-run mode for testing
- ✅ Force mode for unattended execution
- ✅ GUI ISO picker
- ✅ Automatic ISO download (UUP) [planned]
- ✅ Automatic edition/index detection
- ✅ Wrapper chaining for all scripts

**Usage:**
```powershell
# Interactive with prompts
.\src\Fix_0x800f0915.ps1

# Dry-run (no changes)
.\src\Fix_0x800f0915.ps1 -DryRun

# Fully automated
.\src\Fix_0x800f0915.ps1 -Force

# Chain all fixes after completion
.\src\Fix_0x800f0915.ps1 -Chain
```

**What it does:**
1. Checks for Administrator privileges
2. Detects Windows build version
3. Detects or prompts for Windows ISO
4. Mounts ISO if needed
5. Detects install.wim or install.esd
6. Auto-detects Windows edition and index
7. Runs DISM RestoreHealth with correct source
8. Runs SFC /scannow
9. Optionally chains other fix scripts

### Fix_0x80244018.ps1
**Windows Update Error 0x80244018 - Update Service Issues**

Interactive repair workflow with:
- ✅ DISM and SFC scans
- ✅ Windows Update service restart
- ✅ SoftwareDistribution and catroot2 cleanup
- ✅ Registry fixes (ThresholdOptedIn)
- ✅ BITS service check
- ✅ Proxy settings verification
- ✅ Timestamped backups

**Usage:**
```powershell
# Interactive mode with prompts for each step
.\src\Fix_0x80244018.ps1
```

**What it does:**
1. Runs DISM ScanHealth and RestoreHealth
2. Runs SFC /scannow
3. Stops Windows Update services
4. Renames SoftwareDistribution and catroot2 folders (with timestamp backup)
5. Restarts Windows Update services
6. Backs up and removes ThresholdOptedIn registry entry
7. Checks BITS service status
8. Verifies proxy settings
9. Optionally reboots the system

### Fix_NicBootFailure.ps1
**Network adapter fails to start after boot or sleep - any vendor**

Symptom: after a boot or resume from sleep, the wired or Wi-Fi adapter has no network until you
disable and re-enable it in Device Manager. Windows logs the failure, for example Intel
`e1cexpress` Event 24 *"Unable to start the network adapter"*, Kernel-PnP Event 411, or a Code 10
in Device Manager. It is usually a timing race between the driver and the network chip's power-up,
and it affects older Intel (82579, I217/I218/I219), Realtek, Killer and USB adapters.

- ✅ Works with any brand: finds affected adapters from the event log, not from a list of models
- ✅ `-Diagnose` read-only report (driver, failures per boot, failed resumes from sleep)
- ✅ Does nothing on machines without failures (safe in `Run-AllFixes -All`)
- ✅ Dry-run and Force modes; `-Uninstall` restores the original settings
- ✅ Self-healing watchdog that only acts on a logged failure (an unplugged cable never triggers it), max 3 resets

**Usage:**
```powershell
.\src\Fix_NicBootFailure.ps1 -Diagnose               # report only, no admin needed
.\src\Fix_NicBootFailure.ps1 -DryRun                 # preview changes
.\src\Fix_NicBootFailure.ps1                         # apply (prompts once)
.\src\Fix_NicBootFailure.ps1 -AdapterName Ethernet   # target a specific adapter
.\src\Fix_NicBootFailure.ps1 -Uninstall              # remove watchdog, restore settings
```

**What it does:**
1. Turns off the adapter's power-saving features that cause this, where the driver offers them:
   Energy Efficient Ethernet (`*EEE`, Intel `EEELinkAdvertisement`), Intel Reduce Speed On Power
   Down / System Idle Power Saver / Ultra Low Power, Realtek Green Ethernet / Advanced EEE / Power
   Saving Mode / Gigabit Lite, Killer auto power save, and USB selective suspend
2. Stops Windows from powering the adapter off (`PnPCapabilities = 24`)
3. Saves every original value in `C:\ProgramData\WindowsFixes\NicWatchdog\config.json`
4. Installs SYSTEM scheduled task **NIC Boot Watchdog**, triggered at startup, on resume from
   sleep, and when the adapter's driver logs an error. If the adapter failed to start, it disables
   and re-enables the adapter until it is Up
5. Logs to `C:\ProgramData\WindowsFixes\NicWatchdog\watchdog.log`

**Options:** `-Days` (how far back to look, default 30), `-SkipPowerSettings` (watchdog only),
`-TreatDisconnectedAsFailure` (also reset an adapter that is just "Disconnected"; only for a
desktop whose cable is always plugged in and whose driver logs nothing).

**Root-cause fixes** (the watchdog only hides the symptom): a newer driver from the chipset
vendor, a BIOS/UEFI update, and fixing failed resumes from sleep. Each failed resume becomes a cold
boot, which is when adapters fail. `-Diagnose` shows how many there were.

### Fix_SleepResumeFailure.ps1
**PC reboots or stays dead instead of waking from sleep**

Symptom: you put the PC to sleep and, when you wake it, it boots from scratch (open apps are gone)
or never comes back. The System log shows Kernel-Power Event 41 with `SleepInProgress` set: the PC
reset or lost power while asleep. Each failed wake is a cold boot, which can trigger other
boot-time problems (see `Fix_NicBootFailure.ps1`).

- ✅ Read-only by default: no changes unless you ask for them
- ✅ Counts failed vs successful wakes and crashes during sleep/resume
- ✅ Lists devices in an error state and disabled add-in hardware (likely culprits)
- ✅ Checks the hypervisor / Memory Integrity, wake-capable devices, sleep states and BIOS age
- ✅ Recommendations, most likely cause first
- ✅ Optional, reversible changes with `-Undo`

**Usage:**
```powershell
.\src\Fix_SleepResumeFailure.ps1                                # report + recommendations
.\src\Fix_SleepResumeFailure.ps1 -DisableFailedDevices -DryRun  # preview
.\src\Fix_SleepResumeFailure.ps1 -DisableFailedDevices          # disable devices in an error state
.\src\Fix_SleepResumeFailure.ps1 -DisableSleep                   # last resort: sleep timeout = Never
.\src\Fix_SleepResumeFailure.ps1 -Undo                           # re-enable devices, restore timeouts
```

**Typical causes, roughly in order:** an add-in card the board does not support (for example a
Thunderbolt card on a board without a Thunderbolt header). A device disabled in Windows still takes
part in sleep, so remove the card to rule it out. Other causes: a driver crashing on resume, the
Windows hypervisor (Hyper-V / WSL2 / Memory Integrity) on older platforms, and old BIOS, chipset or
graphics firmware. Changes are recorded in `C:\ProgramData\WindowsFixes\SleepResume\state.json`.

## 🛠️ Requirements

- **Windows 10/11** (or Windows Server 2016+)
- **PowerShell 5.1+** (Windows PowerShell or PowerShell Core)
- **Administrator privileges** (required for all fixes)

## 📦 Installation

1. Clone or download this repository:
   ```powershell
   git clone https://github.com/AhsenBaig/Windows-Fixes.git
   cd Windows-Fixes
   ```

2. Run PowerShell as Administrator

3. Set execution policy if needed:
   ```powershell
   Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope CurrentUser
   ```

## 🔧 Module Usage

The `WindowsFixes.psm1` module provides a clean interface to all fixes:

```powershell
# Import the module
Import-Module .\WindowsFixes.psm1

# List available fixes
Get-AvailableFix

# Run specific fixes
Invoke-Fix0x800f0915 -Force
Invoke-Fix0x80244018

# Dry-run mode
Invoke-Fix0x800f0915 -DryRun

# Remove module when done
Remove-Module WindowsFixes
```

## 🤖 Wrapper Script Features

The `Run-AllFixes.ps1` wrapper provides orchestration capabilities with four mutually exclusive modes:

- **Default (Interactive) Mode**: Choose which fixes to run via prompts
- **All Mode**: Run all fixes sequentially (uses -Force where supported)
- **DryRun Mode**: Preview actions without making changes (only for scripts that support it)
- **ListOnly Mode**: Display available fixes without running them
- **Color-coded output**: Easy to read logs
- **Error handling**: Continues even if one fix fails
- **No admin required for ListOnly**: Other modes require Administrator privileges

## 📝 Logging

All scripts generate detailed log files:
- **Location**: Same directory as the script
- **Format**: `Fix_<ErrorCode>_YYYYMMDD_HHMMSS.log`
- **Content**: Complete transcript of all operations
- **Excluded from git**: Log files are in `.gitignore`

## 🧪 Testing

Run the PowerShell linter and tests:

```powershell
# Install PSScriptAnalyzer if not already installed
Install-Module -Name PSScriptAnalyzer -Force -Scope CurrentUser

# Run linter on all scripts
Get-ChildItem -Path .\src -Filter *.ps1 -Recurse | ForEach-Object {
    Invoke-ScriptAnalyzer -Path $_.FullName
}

# Run linter on module
Invoke-ScriptAnalyzer -Path .\WindowsFixes.psm1

# Run linter on wrapper
Invoke-ScriptAnalyzer -Path .\Run-AllFixes.ps1
```

Run the Pester tests (Pester 5+):

```powershell
Install-Module Pester -MinimumVersion 5.5 -Scope CurrentUser -Force -SkipPublisherCheck
Invoke-Pester ./tests -Output Detailed
```

GitHub Actions (`.github/workflows/powershell-ci.yml`) lints every script and runs the Pester tests
under both Windows PowerShell 5.1 and PowerShell 7 on every push and pull request.

## 🚢 Releasing (maintainers)

`.github/workflows/release.yml` builds the download that non-developers use:

- **Actions > Release > Run workflow** and enter a version such as `1.2.0`, **or**
- push a tag: `git tag v1.2.0 && git push origin v1.2.0`

The workflow runs CI first, stamps the version into `WindowsFixes.psd1`, and publishes a GitHub
Release with `WindowsFixes-<version>.zip`, its `.sha256` checksum, and `install.ps1`, which serves
the one-line install. The latest release is what `releases/latest/download/install.ps1` serves.

## 🔒 Security

- All scripts require Administrator privileges
- Registry entries are backed up before modification
- Folders are renamed with timestamps (not deleted)
- DryRun mode available for testing
- No external dependencies or downloads (except optional UUP)
- Code is linted with PSScriptAnalyzer

## 🤝 Contributing

Contributions are welcome! Please:

1. Fork the repository
2. Create a feature branch
3. Follow existing code style
4. Test your changes thoroughly
5. Ensure scripts pass PSScriptAnalyzer and `Invoke-Pester ./tests`
6. New fixes go in `src/Fix_<Name>.ps1` with a `.SYNOPSIS`, plus a matching `Invoke-Fix<Name>`
   function in `WindowsFixes.psm1` and `WindowsFixes.psd1` (the tests check both)
7. Submit a pull request

## 📄 License

MIT License - See [LICENSE](LICENSE) file for details

## 👤 Author

**Ahsen Baig**

## 🐛 Known Issues

- UUP automatic ISO download is not yet implemented
- Some fixes may require a system reboot

## 📚 Additional Resources

- [Microsoft DISM Documentation](https://docs.microsoft.com/en-us/windows-hardware/manufacture/desktop/dism---deployment-image-servicing-and-management-technical-reference-for-windows)
- [Windows Update Troubleshooting](https://support.microsoft.com/en-us/windows/windows-update-troubleshooting)
- [System File Checker](https://support.microsoft.com/en-us/topic/use-the-system-file-checker-tool-to-repair-missing-or-corrupted-system-files-79aa86cb-ca52-166a-92a3-966e85d4094e)

## ⚠️ Disclaimer

These scripts modify system settings and should be used with caution. Always:
- Create a system restore point before running
- Backup important data
- Test in a non-production environment first
- Review the code before running

The authors are not responsible for any damage caused by these scripts.
