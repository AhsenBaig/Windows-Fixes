<#
.SYNOPSIS
    One-line installer for Windows-Fixes: downloads the latest release and opens the fix menu.

.DESCRIPTION
    Usage (PowerShell):
        irm https://github.com/AhsenBaig/Windows-Fixes/releases/latest/download/install.ps1 | iex

    Downloads the latest release zip from GitHub, extracts it to
    %LOCALAPPDATA%\WindowsFixes, and starts WindowsFixes.cmd, which asks for Administrator
    rights and shows the menu. Re-running it updates to the newest release.

.PARAMETER Version
    Release tag to install (e.g. v1.1.0). Default: latest.

.PARAMETER NoLaunch
    Only download and extract; do not open the menu.
#>
[CmdletBinding()]
param(
    [string]$Version = 'latest',
    [switch]$NoLaunch
)

$ErrorActionPreference = 'Stop'
$repo = 'AhsenBaig/Windows-Fixes'
$dest = Join-Path $env:LOCALAPPDATA 'WindowsFixes'

[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$api = if ($Version -eq 'latest') { "https://api.github.com/repos/$repo/releases/latest" }
       else { "https://api.github.com/repos/$repo/releases/tags/$Version" }
Write-Information "Looking up Windows-Fixes release ($Version)..." -InformationAction Continue
$release = Invoke-RestMethod -Uri $api -Headers @{ 'User-Agent' = 'Windows-Fixes-installer' } -UseBasicParsing
$asset = $release.assets | Where-Object name -like 'WindowsFixes-*.zip' | Select-Object -First 1
if (-not $asset) { throw "Release $($release.tag_name) has no WindowsFixes-*.zip asset." }

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("WindowsFixes-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tmp | Out-Null
try {
    $zip = Join-Path $tmp $asset.name
    Write-Information "Downloading $($asset.name)..." -InformationAction Continue
    Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $zip -UseBasicParsing

    $sumAsset = $release.assets | Where-Object name -eq "$($asset.name).sha256" | Select-Object -First 1
    if ($sumAsset) {
        $expected = ((Invoke-RestMethod -Uri $sumAsset.browser_download_url -UseBasicParsing) -split '\s+')[0]
        $actual = (Get-FileHash $zip -Algorithm SHA256).Hash
        if ($expected -and $actual -ne $expected.ToUpper()) { throw "Checksum mismatch for $($asset.name)." }
    }

    if (Test-Path $dest) { Remove-Item $dest -Recurse -Force }
    Expand-Archive -Path $zip -DestinationPath $dest -Force
    Get-ChildItem $dest -Recurse -File | Unblock-File
} finally {
    Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Information "Installed Windows-Fixes $($release.tag_name) to $dest" -InformationAction Continue
if (-not $NoLaunch) {
    Start-Process -FilePath (Join-Path $dest 'WindowsFixes.cmd')
}
