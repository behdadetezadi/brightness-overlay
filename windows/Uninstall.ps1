#Requires -Version 5.1
<#
.SYNOPSIS
    Removes Brightness Overlay: stops the overlay, removes the login launcher and installed files.

.PARAMETER KeepSettings
    Keep level.txt and config.json (so a later reinstall remembers them).

.PARAMETER InstallDir
    For testing. Default: %LOCALAPPDATA%\BrightnessOverlay.

.PARAMETER StartupDir
    For testing. Default: your Startup folder.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\Uninstall.ps1
#>
[CmdletBinding()]
param(
    [switch]$KeepSettings,
    [string]$InstallDir = '',
    [string]$StartupDir = ''
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

if (-not $InstallDir) { $InstallDir = Join-Path $env:LOCALAPPDATA 'BrightnessOverlay' }
if (-not $StartupDir) { $StartupDir = [Environment]::GetFolderPath('Startup') }
$InstallDir = [IO.Path]::GetFullPath($InstallDir).TrimEnd('\')

# 1. Stop the overlay (use the installed copy, or the one next to this script).
$overlayScript = @((Join-Path $InstallDir 'BrightnessOverlay.ps1'), (Join-Path $PSScriptRoot 'BrightnessOverlay.ps1')) |
    Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if ($overlayScript) { & $overlayScript -Stop -StateDir $InstallDir | Out-Null }
else { Write-Host 'BrightnessOverlay.ps1 not found; if an overlay is still on screen, end "powershell.exe" in Task Manager.' -ForegroundColor Yellow }

# 2. Remove the login launcher(s).
foreach ($name in 'Brightness Overlay.vbs', 'Brightness Overlay.lnk') {
    $p = Join-Path $StartupDir $name
    if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force; Write-Host "Removed $p" }
}

# 3. Remove only the files we installed, then the folder if nothing else is in it.
$files = @('BrightnessOverlay.ps1', 'Uninstall.ps1', 'brightness.cmd', 'config.example.json', 'overlay.pid', 'overlay.log')
if (-not $KeepSettings) { $files += 'level.txt', 'config.json' }
foreach ($name in $files) {
    $p = Join-Path $InstallDir $name
    if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue }
}
if ((Test-Path -LiteralPath $InstallDir) -and -not (Get-ChildItem -LiteralPath $InstallDir -Force -ErrorAction SilentlyContinue)) {
    Remove-Item -LiteralPath $InstallDir -Force -ErrorAction SilentlyContinue
    Write-Host "Removed $InstallDir"
}
elseif (Test-Path -LiteralPath $InstallDir) {
    Write-Host "Left $InstallDir in place (it still contains your settings or other files)."
}
Write-Host 'Brightness Overlay uninstalled. Your screen is back to normal.'
