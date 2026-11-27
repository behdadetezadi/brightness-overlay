#Requires -Version 5.1
<#
.SYNOPSIS
    Software screen brightness for PCs whose backlight cannot be controlled.

.DESCRIPTION
    Draws a black, click-through, always-on-top, translucent window over the screen
    and changes its opacity. Global hotkeys (default Ctrl+Alt+Up / Ctrl+Alt+Down)
    make it brighter or dimmer.

    This does NOT change the real backlight. See the README for what that means.

    Running with no arguments (re)starts the overlay at the last saved level.
    The overlay runs as a hidden background PowerShell process.

.PARAMETER Percent
    Brightness to set, 10-100. Saved and restored on the next start.

.PARAMETER Stop
    Remove the overlay and stop listening for hotkeys.

.PARAMETER Status
    Show whether the overlay is running and at what level. Exit code 1 if it is not running.

.PARAMETER Daemon
    Internal. Runs the overlay window in the foreground of the current process.

.PARAMETER StateDir
    Internal. The settings folder, passed to the daemon so that -Stop can recognise it.

.EXAMPLE
    .\BrightnessOverlay.ps1
    Start (or restart) the overlay at the last saved level.

.EXAMPLE
    .\BrightnessOverlay.ps1 -Percent 60

.EXAMPLE
    .\BrightnessOverlay.ps1 -Stop

.NOTES
    Settings live in %LOCALAPPDATA%\BrightnessOverlay (override with the
    BRIGHTNESS_OVERLAY_HOME environment variable): level.txt, config.json, overlay.log.
    Keep this file ASCII-only: Windows PowerShell 5.1 misreads UTF-8 without a BOM.
#>
[CmdletBinding()]
param(
    [ValidateRange(10, 100)][int]$Percent = 0,
    [switch]$Stop,
    [switch]$Status,
    [switch]$Daemon,
    [string]$StateDir = ''
)

Set-StrictMode -Version 2.0
Add-Type -AssemblyName System.Windows.Forms, System.Drawing

# ----------------------------------------------------------------------------
# Paths
# ----------------------------------------------------------------------------
$DataDir = if ($StateDir) { $StateDir }
           elseif ($env:BRIGHTNESS_OVERLAY_HOME) { $env:BRIGHTNESS_OVERLAY_HOME }
           else { Join-Path $env:LOCALAPPDATA 'BrightnessOverlay' }
$DataDir = [IO.Path]::GetFullPath($DataDir).TrimEnd('\')   # no trailing backslash: it would break quoting on a command line
$PidFile    = Join-Path $DataDir 'overlay.pid'
$LevelFile  = Join-Path $DataDir 'level.txt'
$LogFile    = Join-Path $DataDir 'overlay.log'
$ConfigFile = Join-Path $DataDir 'config.json'
New-Item -ItemType Directory -Force -Path $DataDir | Out-Null

# ----------------------------------------------------------------------------
# Helpers
# ----------------------------------------------------------------------------
function Write-OverlayLog([string]$Level, [string]$Message) {
    $line = '{0} {1} {2}' -f (Get-Date -Format 'HH:mm:ss'), $Level, $Message
    try { Add-Content -LiteralPath $LogFile -Value $line -Encoding ASCII } catch { }
}

function Get-SavedLevel {
    $level = 100
    if (Test-Path -LiteralPath $LevelFile) {
        $text = Get-Content -LiteralPath $LevelFile -Raw -ErrorAction SilentlyContinue
        $parsed = 0
        if ($text -and [int]::TryParse($text.Trim(), [ref]$parsed)) {
            $level = [Math]::Max(10, [Math]::Min(100, $parsed))
        }
    }
    return $level
}

# "Ctrl+Alt+Up" -> modifier flags + virtual-key code for RegisterHotKey.
function ConvertTo-Hotkey([string]$Text) {
    $mods = 0
    $key = $null
    foreach ($raw in $Text.Split('+')) {
        $part = $raw.Trim()
        if ($part -eq '') { throw "has an empty key name in '$Text'" }
        switch -Regex ($part) {
            '^(ctrl|control)$'      { $mods = $mods -bor 2; break }
            '^alt$'                 { $mods = $mods -bor 1; break }
            '^shift$'               { $mods = $mods -bor 4; break }
            '^(win|windows|super)$' { $mods = $mods -bor 8; break }
            default {
                if ($null -ne $key) { throw "has more than one non-modifier key in '$Text'" }
                if ($part -notmatch '^[A-Za-z][A-Za-z0-9]*$') { throw "has an unknown key '$part'" }
                try { $key = [Enum]::Parse([System.Windows.Forms.Keys], $part, $true) }
                catch { throw "has an unknown key '$part' (use names from System.Windows.Forms.Keys, e.g. Up, PageDown, F11)" }
            }
        }
    }
    if ($null -eq $key) { throw "needs a key, e.g. 'Ctrl+Alt+Up'" }
    if ($mods -eq 0) { throw "needs at least one modifier (Ctrl, Alt, Shift or Win) in '$Text'" }
    $vk = [int]$key
    if ($vk -le 0 -or $vk -gt 0xFE -or $vk -eq 0x10 -or $vk -eq 0x11 -or $vk -eq 0x12 -or $vk -eq 0x5B -or $vk -eq 0x5C -or ($vk -ge 0xA0 -and $vk -le 0xA5)) {
        throw "uses '$part', which is a modifier or not a normal key"
    }
    return [pscustomobject]@{ Mods = [uint32]$mods; Vk = [uint32]$vk; Text = $Text.Trim() }
}

# Defaults, overridden by config.json. Problems are collected as warnings, never fatal.
function Get-OverlayConfig {
    $cfg = [pscustomobject]@{
        Step        = 10
        Up          = ConvertTo-Hotkey 'Ctrl+Alt+Up'
        Down        = ConvertTo-Hotkey 'Ctrl+Alt+Down'
        PrimaryOnly = $false
        Warnings    = New-Object System.Collections.Generic.List[string]
    }
    if (-not (Test-Path -LiteralPath $ConfigFile)) { return $cfg }

    try { $json = Get-Content -LiteralPath $ConfigFile -Raw | ConvertFrom-Json }
    catch {
        $cfg.Warnings.Add('config.json is not valid JSON; using defaults.')
        return $cfg
    }
    if ($null -eq $json) { return $cfg }

    foreach ($prop in $json.PSObject.Properties) {
        try {
            switch ($prop.Name) {
                'step' {
                    $v = [int]$prop.Value
                    if ($v -lt 1 -or $v -gt 50) { throw 'must be between 1 and 50' }
                    $cfg.Step = $v
                }
                'increaseHotkey'     { $cfg.Up   = ConvertTo-Hotkey ([string]$prop.Value) }
                'decreaseHotkey'     { $cfg.Down = ConvertTo-Hotkey ([string]$prop.Value) }
                'primaryMonitorOnly' {
                    if ($prop.Value -isnot [bool]) { throw 'must be true or false' }
                    $cfg.PrimaryOnly = $prop.Value
                }
                default { $cfg.Warnings.Add("config.json: unknown setting '$($prop.Name)' ignored.") }
            }
        }
        catch { $cfg.Warnings.Add("config.json: '$($prop.Name)' $($_.Exception.Message); using the default.") }
    }
    return $cfg
}

# A process is identified by PID *and* start time, so a recycled PID is never mistaken
# for our daemon (and no WMI is needed for the common case).
function Get-ProcessStamp([System.Diagnostics.Process]$Process) {
    try { return [int64]$Process.StartTime.ToFileTimeUtc() } catch { return [int64]0 }
}

function Get-PidFileProcess {
    if (-not (Test-Path -LiteralPath $PidFile)) { return $null }
    $lines = @(Get-Content -LiteralPath $PidFile -ErrorAction SilentlyContinue)
    $id = 0
    $stamp = [int64]0
    if ($lines.Count -lt 2) { return $null }
    if (-not [int]::TryParse(([string]$lines[0]).Trim(), [ref]$id)) { return $null }
    if (-not [int64]::TryParse(([string]$lines[1]).Trim(), [ref]$stamp)) { return $null }
    $proc = Get-Process -Id $id -ErrorAction SilentlyContinue
    if ($proc -and (Get-ProcessStamp $proc) -eq $stamp) { return $proc }
    return $null
}

# Every overlay daemon that belongs to this settings folder: the one in the pid file, plus
# any orphan (for example if its launcher was interrupted before the pid file was written).
function Get-DaemonProcesses {
    $found = @{}
    $viaFile = Get-PidFileProcess
    if ($viaFile) { $found[[int]$viaFile.Id] = $viaFile }
    try {
        $needle = '-StateDir "' + $DataDir + '"'
        foreach ($c in @(Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe'" -ErrorAction Stop)) {
            $cl = [string]$c.CommandLine
            if ($c.ProcessId -ne $PID -and $cl.Contains('-Daemon') -and $cl.Contains($needle)) {
                $p = Get-Process -Id $c.ProcessId -ErrorAction SilentlyContinue
                if ($p) { $found[[int]$p.Id] = $p }
            }
        }
    }
    catch { }   # WMI unavailable: the pid file alone still works
    return @($found.Values)
}

function Stop-Daemon {
    $procs = @(Get-DaemonProcesses)
    foreach ($p in $procs) {
        Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
        try { [void]$p.WaitForExit(3000) } catch { }
    }
    Remove-Item -LiteralPath $PidFile -Force -ErrorAction SilentlyContinue
    return $procs.Count
}

# ----------------------------------------------------------------------------
# Launcher mode: stop / status / (re)start the hidden background process
# ----------------------------------------------------------------------------
if (-not $Daemon) {
    $cfg = Get-OverlayConfig

    if ($Status) {
        $procs = @(Get-DaemonProcesses)
        if ($procs.Count -gt 0) {
            $ids = ($procs | ForEach-Object { $_.Id }) -join ', '
            Write-Host ("Running (PID {0}) at {1}% brightness." -f $ids, (Get-SavedLevel))
            if ($procs.Count -gt 1) { Write-Host 'More than one overlay is running. Run the script with no arguments to reset to one.' -ForegroundColor Yellow }
            Write-Host ("Brighter: {0}   Dimmer: {1}   Step: {2}%" -f $cfg.Up.Text, $cfg.Down.Text, $cfg.Step)
            Write-Host "Settings folder: $DataDir"
            exit 0
        }
        Write-Host "Not running. Start it with: $PSCommandPath"
        exit 1
    }

    $stopped = Stop-Daemon
    if ($Stop) {
        if ($stopped -gt 0) { Write-Host 'Overlay stopped.' } else { Write-Host 'No overlay was running.' }
        exit 0
    }

    if ($Percent -gt 0) { Set-Content -LiteralPath $LevelFile -Value $Percent -Encoding ASCII }

    # Clear the previous run's log first; otherwise its old READY line would be mistaken for this run's.
    Remove-Item -LiteralPath $LogFile -Force -ErrorAction SilentlyContinue

    # Always use Windows PowerShell 5.1 for the window: it ships with every Windows 10/11.
    $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden',
                 '-File', "`"$PSCommandPath`"", '-Daemon', '-StateDir', "`"$DataDir`"")
    $child = Start-Process -FilePath $psExe -WindowStyle Hidden -PassThru -ArgumentList $argList

    # Wait for the daemon to report READY (or an error) in its log.
    $outcome = 'timeout'
    $logLines = @()
    $deadline = (Get-Date).AddSeconds(20)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Milliseconds 200
        $logLines = @(Get-Content -LiteralPath $LogFile -ErrorAction SilentlyContinue)
        if ($logLines -match ' READY ') { $outcome = 'ready'; break }
        if ($logLines -match ' ERROR ') { $outcome = 'error'; break }
        if ($child.HasExited) { $outcome = 'exited'; break }
    }

    foreach ($w in @($logLines -match ' (WARN|ERROR) ')) { Write-Host $w -ForegroundColor Yellow }
    foreach ($w in $cfg.Warnings) { Write-Host "WARNING: $w" -ForegroundColor Yellow }

    if ($outcome -eq 'ready') {
        Write-Host ("Brightness {0}% - {1} = brighter, {2} = dimmer" -f (Get-SavedLevel), $cfg.Up.Text, $cfg.Down.Text)
        exit 0
    }
    Write-Host "The overlay did not start ($outcome). See the log: $LogFile" -ForegroundColor Red
    exit 1
}

# ----------------------------------------------------------------------------
# Daemon mode: overlay window + global hotkeys (runs until killed)
# ----------------------------------------------------------------------------
Write-OverlayLog 'INFO' ("starting, pid={0}, PowerShell {1}" -f $PID, $PSVersionTable.PSVersion)
try {
    $cfg = Get-OverlayConfig
    foreach ($w in $cfg.Warnings) { Write-OverlayLog 'WARN' $w }

    # C# 5 syntax only: Windows PowerShell 5.1 compiles this with the .NET Framework compiler.
    $source = @'
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public class BrightnessOverlayForm : Form
{
    [DllImport("user32.dll")] static extern bool RegisterHotKey(IntPtr h, int id, uint mods, uint vk);
    [DllImport("user32.dll")] static extern bool UnregisterHotKey(IntPtr h, int id);
    [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);

    static readonly IntPtr HWND_TOPMOST = new IntPtr(-1);
    const uint SWP_NOSIZE = 0x1, SWP_NOMOVE = 0x2, SWP_NOACTIVATE = 0x10, SWP_NOOWNERZORDER = 0x200;
    const int WM_HOTKEY = 0x0312, WM_DISPLAYCHANGE = 0x007E;
    const int MinLevel = 10, MaxLevel = 100;

    readonly string levelFile, logFile, upName, downName;
    readonly int step;
    readonly bool primaryOnly;
    readonly uint upMods, upVk, downMods, downVk;
    int level;
    bool upOk, downOk;
    readonly Timer topmost = new Timer();

    public BrightnessOverlayForm(string levelFile, string logFile, int step, bool primaryOnly,
        uint upMods, uint upVk, string upName, uint downMods, uint downVk, string downName)
    {
        this.levelFile = levelFile; this.logFile = logFile; this.step = step; this.primaryOnly = primaryOnly;
        this.upMods = upMods; this.upVk = upVk; this.upName = upName;
        this.downMods = downMods; this.downVk = downVk; this.downName = downName;

        int saved;
        level = File.Exists(levelFile) && int.TryParse(File.ReadAllText(levelFile).Trim(), out saved) ? saved : 100;
        level = Math.Max(MinLevel, Math.Min(MaxLevel, level));

        FormBorderStyle = FormBorderStyle.None;
        StartPosition = FormStartPosition.Manual;
        BackColor = System.Drawing.Color.Black;
        ShowInTaskbar = false;
        TopMost = true;
        FitToScreen();
        Apply();

        // Re-raise above other topmost windows without ever activating/focusing the overlay.
        topmost.Interval = 2000;
        topmost.Tick += (s, e) => SetWindowPos(Handle, HWND_TOPMOST, 0, 0, 0, 0,
            SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_NOOWNERZORDER);
        topmost.Start();
    }

    // Layered + click-through + hidden from Alt+Tab + never takes focus.
    // 0x80000 WS_EX_LAYERED | 0x20 WS_EX_TRANSPARENT | 0x80 WS_EX_TOOLWINDOW | 0x08000000 WS_EX_NOACTIVATE
    protected override CreateParams CreateParams
    {
        get { var cp = base.CreateParams; cp.ExStyle |= 0x80000 | 0x20 | 0x80 | 0x08000000; return cp; }
    }
    protected override bool ShowWithoutActivation { get { return true; } }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        upOk = RegisterHotKey(Handle, 1, upMods, upVk);
        downOk = RegisterHotKey(Handle, 2, downMods, downVk);
        if (!upOk) Log("WARN", "hotkey '" + upName + "' (brighter) could not be registered - another program may be using it");
        if (!downOk) Log("WARN", "hotkey '" + downName + "' (dimmer) could not be registered - another program may be using it");
    }

    protected override void OnShown(EventArgs e)
    {
        base.OnShown(e);
        Log("READY", "level=" + level + " up=" + (upOk ? "ok" : "FAILED") + " down=" + (downOk ? "ok" : "FAILED") +
            " bounds=" + Bounds.X + "," + Bounds.Y + "," + Bounds.Width + "x" + Bounds.Height);
    }

    protected override void OnFormClosed(FormClosedEventArgs e)
    {
        UnregisterHotKey(Handle, 1);
        UnregisterHotKey(Handle, 2);
        base.OnFormClosed(e);
    }

    protected override void WndProc(ref Message m)
    {
        if (m.Msg == WM_HOTKEY)
        {
            level = Math.Max(MinLevel, Math.Min(MaxLevel, level + ((int)m.WParam == 1 ? step : -step)));
            Apply();
            try { File.WriteAllText(levelFile, level.ToString()); } catch { }
        }
        else if (m.Msg == WM_DISPLAYCHANGE)
        {
            FitToScreen(); // monitor plugged/unplugged or resolution changed
        }
        base.WndProc(ref m);
    }

    void FitToScreen()
    {
        Bounds = primaryOnly ? Screen.PrimaryScreen.Bounds : SystemInformation.VirtualScreen;
    }

    void Apply() { Opacity = (100 - level) / 100.0; }

    void Log(string kind, string text)
    {
        try { File.AppendAllText(logFile, DateTime.Now.ToString("HH:mm:ss") + " " + kind + " " + text + Environment.NewLine); }
        catch { }
    }
}
'@
    Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition $source -Language CSharp

    Set-Content -LiteralPath $PidFile -Value @([string]$PID, [string](Get-ProcessStamp (Get-Process -Id $PID))) -Encoding ASCII
    $form = New-Object BrightnessOverlayForm -ArgumentList @(
        $LevelFile, $LogFile, [int]$cfg.Step, [bool]$cfg.PrimaryOnly,
        [uint32]$cfg.Up.Mods, [uint32]$cfg.Up.Vk, [string]$cfg.Up.Text,
        [uint32]$cfg.Down.Mods, [uint32]$cfg.Down.Vk, [string]$cfg.Down.Text)
    [System.Windows.Forms.Application]::Run($form)
}
catch {
    Write-OverlayLog 'ERROR' $_.Exception.Message
    exit 1
}
finally {
    $mine = @(Get-Content -LiteralPath $PidFile -ErrorAction SilentlyContinue) | Select-Object -First 1
    if ("$mine".Trim() -eq "$PID") { Remove-Item -LiteralPath $PidFile -Force -ErrorAction SilentlyContinue }
}
