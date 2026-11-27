#Requires -Version 5.1
<#
.SYNOPSIS
    Installs Brightness Overlay for the current user. No administrator rights needed.

.DESCRIPTION
    - Copies the script to %LOCALAPPDATA%\BrightnessOverlay
    - Adds a launcher to your Startup folder so the overlay returns at every login
    - Starts the overlay now

    Safe to run again (it updates the installed copy and keeps your settings).

.PARAMETER Launcher
    How to start the overlay at login:
      auto      (default) a tiny .vbs launcher (runs with no console flash), or a shortcut if
                Windows Script Host is not available
      vbs       force the .vbs launcher
      shortcut  a .lnk shortcut (use this if your antivirus dislikes .vbs files; a console
                window may flash for a moment at login)

.PARAMETER NoStartup
    Do not start the overlay automatically at login.

.PARAMETER NoStart
    Install only; do not start the overlay now.

.PARAMETER InstallDir
    For testing. Where to install. Default: %LOCALAPPDATA%\BrightnessOverlay.

.PARAMETER StartupDir
    For testing. Where to put the login launcher. Default: your Startup folder.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\Install.ps1
#>
[CmdletBinding()]
param(
    [ValidateSet('auto', 'vbs', 'shortcut')][string]$Launcher = 'auto',
    [switch]$NoStartup,
    [switch]$NoStart,
    [string]$InstallDir = '',
    [string]$StartupDir = ''
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

if (-not $InstallDir) { $InstallDir = Join-Path $env:LOCALAPPDATA 'BrightnessOverlay' }
if (-not $StartupDir) { $StartupDir = [Environment]::GetFolderPath('Startup') }
$InstallDir = [IO.Path]::GetFullPath($InstallDir).TrimEnd('\')
$sourceDir = $PSScriptRoot

if (-not (Test-Path -LiteralPath (Join-Path $sourceDir 'BrightnessOverlay.ps1'))) {
    throw "BrightnessOverlay.ps1 was not found next to this installer ($sourceDir). Run Install from the extracted 'windows' folder."
}

# 1. Copy files ---------------------------------------------------------------
New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
foreach ($name in 'BrightnessOverlay.ps1', 'Uninstall.ps1', 'brightness.cmd', 'config.example.json') {
    $from = Join-Path $sourceDir $name
    $to = Join-Path $InstallDir $name
    if (-not (Test-Path -LiteralPath $from)) { continue }
    if ([IO.Path]::GetFullPath($from) -ne [IO.Path]::GetFullPath($to)) { Copy-Item -LiteralPath $from -Destination $to -Force }
    Unblock-File -LiteralPath $to -ErrorAction SilentlyContinue   # drop the "downloaded from the internet" mark
}
Write-Host "Installed to: $InstallDir"

$scriptPath = Join-Path $InstallDir 'BrightnessOverlay.ps1'
$psArgs = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -StateDir "{1}"' -f $scriptPath, $InstallDir

# 2. Start at login -----------------------------------------------------------
$vbsPath = Join-Path $StartupDir 'Brightness Overlay.vbs'
$lnkPath = Join-Path $StartupDir 'Brightness Overlay.lnk'
Remove-Item -LiteralPath $vbsPath, $lnkPath -Force -ErrorAction SilentlyContinue   # exactly one launcher, ever

if ($NoStartup) {
    Write-Host 'Login start: skipped (-NoStartup).'
}
else {
    New-Item -ItemType Directory -Force -Path $StartupDir | Out-Null
    $hasWsh = Test-Path -LiteralPath (Join-Path $env:SystemRoot 'System32\wscript.exe')
    $mode = if ($Launcher -eq 'auto') { if ($hasWsh) { 'vbs' } else { 'shortcut' } } else { $Launcher }

    if ($mode -eq 'vbs') {
        $vbs = @(
            "' Brightness Overlay: starts the overlay at login without flashing a console window.",
            "' Created by Install.ps1. Delete this file (or run Uninstall) to stop it starting at login.",
            ('CreateObject("WScript.Shell").Run "powershell.exe ' + ($psArgs -replace '"', '""') + '", 0, False')
        )
        # UTF-16 so folder names with accented characters survive.
        Set-Content -LiteralPath $vbsPath -Value $vbs -Encoding Unicode
        Write-Host "Login start: $vbsPath"
    }
    else {
        $shell = New-Object -ComObject WScript.Shell
        $lnk = $shell.CreateShortcut($lnkPath)
        $lnk.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $lnk.Arguments = $psArgs
        $lnk.WorkingDirectory = $InstallDir
        $lnk.WindowStyle = 7   # minimized
        $lnk.Description = 'Brightness Overlay'
        $lnk.Save()
        Write-Host "Login start: $lnkPath"
    }
}

# 3. Start now ----------------------------------------------------------------
if ($NoStart) {
    Write-Host 'Not started (-NoStart).'
}
else {
    & $scriptPath -StateDir $InstallDir
    if ($LASTEXITCODE -ne 0) { Write-Host 'The overlay did not start; see the message above.' -ForegroundColor Red; exit 1 }
}

Write-Host ''
Write-Host 'Done.'
Write-Host "  Change settings:  copy config.example.json to config.json in $InstallDir, edit it, then run brightness.cmd"
Write-Host '  Uninstall:        run Uninstall.cmd (or Uninstall.ps1) from this folder or from the install folder'
