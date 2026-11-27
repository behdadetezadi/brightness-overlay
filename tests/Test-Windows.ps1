#Requires -Version 5.1
<#
.SYNOPSIS
    End-to-end smoke test for windows\BrightnessOverlay.ps1.

.DESCRIPTION
    This is an INTERACTIVE test. It runs on your real desktop for about a minute:
      - it starts overlays, so your screen will dim and brighten,
      - it shows a few small gray squares near the screen edges (to measure brightness),
      - it sends synthetic key presses (Ctrl+Alt+Shift+PageUp/PageDown) to test hotkeys.
    Do not type or click while it runs.

    It uses an isolated settings folder (BRIGHTNESS_OVERLAY_HOME) and non-default hotkeys,
    so it does not touch an overlay you have installed. If you already have one running,
    the two stack (darker screen); the measurements are relative, so the test still works.

.PARAMETER ScriptPath
    Path to BrightnessOverlay.ps1 (defaults to the one in this repository).

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File tests\Test-Windows.ps1
#>
[CmdletBinding()]
param([string]$ScriptPath = '')

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
# ($PSScriptRoot is not reliably set inside param() defaults in Windows PowerShell 5.1.)
if (-not $ScriptPath) { $ScriptPath = Join-Path $PSScriptRoot '..\windows\BrightnessOverlay.ps1' }
$ScriptPath = (Resolve-Path -LiteralPath $ScriptPath).Path

Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public class GrayBox : Form {
    protected override bool ShowWithoutActivation { get { return true; } }
}

public static class TestNative {
    public delegate bool EnumProc(IntPtr h, IntPtr l);
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr l);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h, int idx);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] static extern bool GetLayeredWindowAttributes(IntPtr h, out uint key, out byte alpha, out uint flags);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] public static extern bool RegisterHotKey(IntPtr h, int id, uint mods, uint vk);
    [DllImport("user32.dll")] public static extern bool UnregisterHotKey(IntPtr h, int id);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);

    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr h);
    [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr h, IntPtr dc);
    [DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleDC(IntPtr dc);
    [DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleBitmap(IntPtr dc, int w, int h);
    [DllImport("gdi32.dll")] static extern IntPtr SelectObject(IntPtr dc, IntPtr obj);
    [DllImport("gdi32.dll")] static extern bool BitBlt(IntPtr dst, int x, int y, int w, int h, IntPtr src, int sx, int sy, int rop);
    [DllImport("gdi32.dll")] static extern uint GetPixel(IntPtr dc, int x, int y);
    [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr o);
    [DllImport("gdi32.dll")] static extern bool DeleteDC(IntPtr dc);

    // Green channel of one on-screen pixel. SRCCOPY | CAPTUREBLT so layered windows (our overlay) are included.
    public static int PixelGreen(int x, int y) {
        IntPtr screen = GetDC(IntPtr.Zero);
        IntPtr mem = CreateCompatibleDC(screen);
        IntPtr bmp = CreateCompatibleBitmap(screen, 1, 1);
        IntPtr old = SelectObject(mem, bmp);
        BitBlt(mem, 0, 0, 1, 1, screen, x, y, 0x00CC0020 | 0x40000000);
        uint c = GetPixel(mem, 0, 0);
        SelectObject(mem, old); DeleteObject(bmp); DeleteDC(mem); ReleaseDC(IntPtr.Zero, screen);
        return (int)((c >> 8) & 0xFF);
    }

    public static IntPtr FindVisibleWindow(uint pid) {
        IntPtr found = IntPtr.Zero;
        EnumWindows(delegate(IntPtr h, IntPtr l) {
            uint p; GetWindowThreadProcessId(h, out p);
            if (p == pid && IsWindowVisible(h)) { found = h; return false; }
            return true;
        }, IntPtr.Zero);
        return found;
    }
    public static int ExStyle(IntPtr h) { return GetWindowLong(h, -20); }
    public static int[] Rect(IntPtr h) { RECT r; GetWindowRect(h, out r); return new int[] { r.Left, r.Top, r.Right, r.Bottom }; }
    public static int Alpha(IntPtr h) { uint k, f; byte a; GetLayeredWindowAttributes(h, out k, out a, out f); return a; }
}
'@

# Work in physical pixels. Otherwise, on a scaled display (125%, 150%...), window coordinates are
# scaled but GDI screen capture is not, and we would sample the wrong pixels.
[void][TestNative]::SetProcessDPIAware()

# --- tiny assertion framework ------------------------------------------------
$script:Pass = 0
$script:Fail = 0
function Assert-That([bool]$Condition, [string]$Name, [string]$Detail = '') {
    if ($Condition) { $script:Pass++; Write-Host "  PASS  $Name" -ForegroundColor Green }
    else { $script:Fail++; Write-Host "  FAIL  $Name  $Detail" -ForegroundColor Red }
}
function Wait-Pump([int]$Milliseconds) {
    $end = [DateTime]::Now.AddMilliseconds($Milliseconds)
    while ([DateTime]::Now -lt $end) { [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 25 }
}

# --- helpers -----------------------------------------------------------------
$TestHome = Join-Path ([IO.Path]::GetTempPath()) ('brightness-overlay-test-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path $TestHome | Out-Null
$env:BRIGHTNESS_OVERLAY_HOME = $TestHome
$LevelFile = Join-Path $TestHome 'level.txt'
$LogFile = Join-Path $TestHome 'overlay.log'
$PidFile = Join-Path $TestHome 'overlay.pid'

function Set-TestConfig([hashtable]$Settings) {
    ($Settings | ConvertTo-Json) | Set-Content -LiteralPath (Join-Path $TestHome 'config.json') -Encoding ASCII
}
function Invoke-Overlay([string[]]$Arguments) {
    # Run the launcher in a child PowerShell so its exit code is isolated; capture all output.
    $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ScriptPath @Arguments 2>&1 | Out-String
    return [pscustomobject]@{ Output = $out; ExitCode = $LASTEXITCODE }
}
function Get-DaemonId { if (Test-Path $PidFile) { [int]((Get-Content $PidFile | Select-Object -First 1).Trim()) } else { 0 } }
function Get-OverlayWindow { [TestNative]::FindVisibleWindow([uint32](Get-DaemonId)) }
function Read-Level { if (Test-Path $LevelFile) { [int]((Get-Content $LevelFile -Raw).Trim()) } else { -1 } }

function Send-Combo([int[]]$Keys) {
    foreach ($k in $Keys) { [TestNative]::keybd_event([byte]$k, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 15 }
    foreach ($k in [array]($Keys[($Keys.Length - 1)..0])) { [TestNative]::keybd_event([byte]$k, 0, 2, [UIntPtr]::Zero); Start-Sleep -Milliseconds 15 }
}
$VK_CTRL = 0x11; $VK_ALT = 0x12; $VK_SHIFT = 0x10; $VK_PGUP = 0x21; $VK_PGDN = 0x22
function Press-Brighter { Send-Combo @($VK_CTRL, $VK_ALT, $VK_SHIFT, $VK_PGUP) }
function Press-Dimmer   { Send-Combo @($VK_CTRL, $VK_ALT, $VK_SHIFT, $VK_PGDN) }
function Wait-LevelChange([int]$From, [int]$TimeoutMs = 2000) {
    $end = [DateTime]::Now.AddMilliseconds($TimeoutMs)
    while ([DateTime]::Now -lt $end) { if ((Read-Level) -ne $From) { break }; Wait-Pump 50 }
    return Read-Level
}

# Gray reference squares (normal windows beneath the overlay) so we can measure real on-screen brightness.
$vs = [System.Windows.Forms.SystemInformation]::VirtualScreen
$spots = @(
    @{ Name = 'top-left';     X = $vs.Left + 6;                Y = $vs.Top + 6 },
    @{ Name = 'top-right';    X = $vs.Right - 150;             Y = $vs.Top + 6 },
    @{ Name = 'center';       X = [int]($vs.Left + $vs.Width / 2); Y = [int]($vs.Top + $vs.Height / 2) },
    @{ Name = 'bottom-left';  X = $vs.Left + 6;                Y = $vs.Bottom - 140 }
)
$boxes = @()
function Show-GrayBoxes {
    foreach ($s in $spots) {
        $f = New-Object GrayBox
        $f.FormBorderStyle = 'None'; $f.StartPosition = 'Manual'; $f.ShowInTaskbar = $false
        $f.BackColor = [System.Drawing.Color]::FromArgb(200, 200, 200)
        $f.Bounds = New-Object System.Drawing.Rectangle $s.X, $s.Y, 140, 40
        $f.TopMost = $true
        $f.Show()
        $script:boxes += $f
    }
    Wait-Pump 300
}
function Get-Brightness([hashtable]$Spot) {
    return [TestNative]::PixelGreen($Spot.X + 70, $Spot.Y + 20)
}
function Get-DaemonCount {
    @(Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -and $_.CommandLine.Contains('-Daemon') -and $_.CommandLine.Contains($TestHome) }).Count
}

$inst = $null
try {
    Write-Host "`nBrightness Overlay - Windows end-to-end test" -ForegroundColor Cyan
    Write-Host "Script: $ScriptPath"
    Write-Host "Isolated settings folder: $TestHome"
    Write-Host "Screen: $($vs.Width)x$($vs.Height) (as seen by this process)`n"

    # -- 1. start, window properties ------------------------------------------
    Write-Host '1. Start and window properties' -ForegroundColor Cyan
    Set-TestConfig @{ increaseHotkey = 'Ctrl+Alt+Shift+PageUp'; decreaseHotkey = 'Ctrl+Alt+Shift+PageDown'; step = 10 }
    $r = Invoke-Overlay @('-Percent', '100')
    Assert-That ($r.ExitCode -eq 0) 'launcher exits 0' $r.Output
    Assert-That ($r.Output -match 'Ctrl\+Alt\+Shift\+PageUp') 'launcher prints the configured hotkeys' $r.Output
    $log = Get-Content $LogFile -Raw
    Assert-That ($log -match 'READY level=100 up=ok down=ok') 'log reports READY with both hotkeys registered' $log

    $hwnd = Get-OverlayWindow
    Assert-That ($hwnd -ne [IntPtr]::Zero) 'overlay window exists and is visible'
    $ex = [TestNative]::ExStyle($hwnd)
    Assert-That (($ex -band 0x80000) -ne 0) 'window is layered (WS_EX_LAYERED)'
    Assert-That (($ex -band 0x20) -ne 0) 'window is click-through (WS_EX_TRANSPARENT)'
    Assert-That (($ex -band 0x08000000) -ne 0) 'window never takes focus (WS_EX_NOACTIVATE)'
    Assert-That (($ex -band 0x80) -ne 0) 'window is hidden from Alt+Tab (WS_EX_TOOLWINDOW)'
    Assert-That (($ex -band 0x8) -ne 0) 'window is topmost (WS_EX_TOPMOST)'
    $rect = [TestNative]::Rect($hwnd)
    Assert-That ($rect[0] -eq $vs.Left -and $rect[1] -eq $vs.Top -and $rect[2] -eq $vs.Right -and $rect[3] -eq $vs.Bottom) 'window covers the whole virtual screen' ($rect -join ',')

    # -- 2. real on-screen brightness -----------------------------------------
    Write-Host "`n2. Measured on-screen brightness (gray reference squares)" -ForegroundColor Cyan
    Show-GrayBoxes
    Wait-Pump 2600   # the overlay re-raises itself above other topmost windows every 2 s
    $base = @{}
    foreach ($s in $spots) { $base[$s.Name] = Get-Brightness $s }
    Write-Host ("  baseline @100%: " + (($spots | ForEach-Object { "$($_.Name)=$($base[$_.Name])" }) -join '  '))
    $bmin = ($base.Values | Measure-Object -Minimum).Minimum
    $bmax = ($base.Values | Measure-Object -Maximum).Maximum
    Assert-That (($bmax - $bmin) -le 3 -and $bmin -gt 20) 'all reference squares are visible and read the same gray' "min $bmin, max $bmax"

    foreach ($L in 70, 40, 10) {
        $r = Invoke-Overlay @('-Percent', "$L")
        Assert-That ($r.ExitCode -eq 0) "set $L% (launcher exit 0)" $r.Output
        Wait-Pump 2600
        $hwnd = Get-OverlayWindow
        $expectedAlpha = [int][Math]::Round(255 * (100 - $L) / 100)
        $alpha = [TestNative]::Alpha($hwnd)
        Assert-That ([Math]::Abs($alpha - $expectedAlpha) -le 1) "window alpha at $L% is about $expectedAlpha" "got $alpha"
        foreach ($s in $spots) {
            $got = Get-Brightness $s
            $want = $base[$s.Name] * $L / 100
            Assert-That ([Math]::Abs($got - $want) -le [Math]::Max(4, $want * 0.06)) "$L% brightness at $($s.Name): expected ~$([int]$want), measured $got" "baseline $($base[$s.Name])"
        }
    }

    Assert-That ((Get-DaemonCount) -eq 1) 'exactly one overlay process after repeated restarts' "found $(Get-DaemonCount)"

    # -- 3. hotkeys ------------------------------------------------------------
    Write-Host "`n3. Global hotkeys (synthetic key presses)" -ForegroundColor Cyan
    [void](Invoke-Overlay @('-Percent', '50')); Wait-Pump 500
    Press-Dimmer;   Assert-That ((Wait-LevelChange 50) -eq 40) 'Ctrl+Alt+Shift+PageDown: 50 -> 40'
    Press-Brighter; Assert-That ((Wait-LevelChange 40) -eq 50) 'Ctrl+Alt+Shift+PageUp: 40 -> 50'
    [void](Invoke-Overlay @('-Percent', '20')); Wait-Pump 500
    Press-Dimmer;   Assert-That ((Wait-LevelChange 20) -eq 10) 'dimmer hotkey reaches the 10% floor'
    Press-Dimmer;   Wait-Pump 500
    Assert-That ((Read-Level) -eq 10) 'cannot dim below 10% (screen never goes fully black)' "level is $(Read-Level)"
    Assert-That ([TestNative]::Alpha((Get-OverlayWindow)) -le 230) 'overlay alpha stays below fully opaque at the floor'
    [void](Invoke-Overlay @('-Percent', '90')); Wait-Pump 500
    Press-Brighter; Assert-That ((Wait-LevelChange 90) -eq 100) 'brighter hotkey reaches the 100% ceiling'
    Press-Brighter; Wait-Pump 500
    Assert-That ((Read-Level) -eq 100) 'cannot brighten above 100%' "level is $(Read-Level)"

    # -- 4. persistence, status, stop ------------------------------------------
    Write-Host "`n4. Persistence, status, stop" -ForegroundColor Cyan
    [void](Invoke-Overlay @('-Percent', '60')); Wait-Pump 500
    Press-Dimmer; [void](Wait-LevelChange 60)          # 60 -> 50 via hotkey
    $r = Invoke-Overlay @()                            # restart with no arguments
    Assert-That ($r.Output -match 'Brightness 50%') 'restart without arguments restores the last level (hotkey change persisted)' $r.Output
    $r = Invoke-Overlay @('-Status')
    Assert-That ($r.ExitCode -eq 0 -and $r.Output -match 'Running') '-Status reports running (exit 0)' $r.Output
    $id = Get-DaemonId
    $r = Invoke-Overlay @('-Stop')
    Wait-Pump 600
    Assert-That ($null -eq (Get-Process -Id $id -ErrorAction SilentlyContinue)) '-Stop ends the overlay process'
    Assert-That (-not (Test-Path $PidFile)) '-Stop removes the pid file'
    $r = Invoke-Overlay @('-Status')
    Assert-That ($r.ExitCode -eq 1 -and $r.Output -match 'Not running') '-Status reports not running (exit 1)' $r.Output
    foreach ($s in $spots) {
        $got = Get-Brightness $s
        Assert-That ([Math]::Abs($got - $base[$s.Name]) -le 4) "after -Stop the screen is back to full brightness at $($s.Name)" "got $got, baseline $($base[$s.Name])"
    }

    Write-Host "`n4b. Overlay whose pid file was lost (the failure that strands an overlay on screen)" -ForegroundColor Cyan
    [void](Invoke-Overlay @('-Percent', '100'))
    Remove-Item -LiteralPath $PidFile -Force
    $r = Invoke-Overlay @('-Status')
    Assert-That ($r.ExitCode -eq 0 -and $r.Output -match 'Running') '-Status still finds an overlay with no pid file' $r.Output
    [void](Invoke-Overlay @('-Stop'))
    Assert-That ((Get-DaemonCount) -eq 0) '-Stop removes an overlay even when its pid file is gone' "found $(Get-DaemonCount)"

    # -- 5. bad config never prevents startup ----------------------------------
    Write-Host "`n5. Invalid config.json" -ForegroundColor Cyan
    Set-TestConfig @{ increaseHotkey = 'Ctrl+Alt+Shift+PageUp'; decreaseHotkey = 'Ctrl+Nope'; step = 999; colour = 'red' }
    $r = Invoke-Overlay @('-Percent', '100')
    Assert-That ($r.ExitCode -eq 0) 'starts despite a bad config' $r.Output
    Assert-That ($r.Output -match "decreaseHotkey" -and $r.Output -match "step" -and $r.Output -match "unknown setting 'colour'") 'each problem is reported as a warning' $r.Output
    [void](Invoke-Overlay @('-Stop'))
    Set-Content -LiteralPath (Join-Path $TestHome 'config.json') -Value '{ this is not json' -Encoding ASCII
    $r = Invoke-Overlay @('-Percent', '100')
    Assert-That ($r.ExitCode -eq 0 -and $r.Output -match 'not valid JSON') 'broken JSON is reported and defaults are used' $r.Output
    [void](Invoke-Overlay @('-Stop'))

    # -- 6. hotkey conflict is reported, not silent -----------------------------
    Write-Host "`n6. Hotkey already taken by another program" -ForegroundColor Cyan
    $mods = 2 -bor 1 -bor 4; $vkF9 = 0x78
    $held = [TestNative]::RegisterHotKey([IntPtr]::Zero, 9001, [uint32]$mods, [uint32]$vkF9)
    Assert-That $held 'test setup: this process holds Ctrl+Alt+Shift+F9'
    Set-TestConfig @{ increaseHotkey = 'Ctrl+Alt+Shift+F9'; decreaseHotkey = 'Ctrl+Alt+Shift+PageDown' }
    $r = Invoke-Overlay @('-Percent', '100')
    Assert-That ($r.Output -match 'could not be registered' -and $r.Output -match 'Ctrl\+Alt\+Shift\+F9') 'launcher warns which hotkey is taken' $r.Output
    Assert-That ((Get-Content $LogFile -Raw) -match 'down=ok') 'the other hotkey still works'
    [void](Invoke-Overlay @('-Stop'))
    [void][TestNative]::UnregisterHotKey([IntPtr]::Zero, 9001)

    # -- 7. primary monitor only -------------------------------------------------
    Write-Host "`n7. primaryMonitorOnly" -ForegroundColor Cyan
    Set-TestConfig @{ primaryMonitorOnly = $true; increaseHotkey = 'Ctrl+Alt+Shift+PageUp'; decreaseHotkey = 'Ctrl+Alt+Shift+PageDown' }
    $r = Invoke-Overlay @('-Percent', '100')
    Assert-That ($r.ExitCode -eq 0) 'starts with primaryMonitorOnly' $r.Output
    $pb = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $rect = [TestNative]::Rect((Get-OverlayWindow))
    Assert-That ($rect[0] -eq $pb.Left -and $rect[1] -eq $pb.Top -and $rect[2] -eq $pb.Right -and $rect[3] -eq $pb.Bottom) 'overlay covers exactly the primary monitor' ($rect -join ',')
    if ([System.Windows.Forms.Screen]::AllScreens.Count -lt 2) { Write-Host '  (only one monitor here, so this cannot show that other monitors are left alone)' -ForegroundColor DarkYellow }
    [void](Invoke-Overlay @('-Stop'))

    # -- 8. installer, login launchers, uninstaller (in throwaway folders; your real install is untouched) --
    Write-Host "`n8. Installer, login launcher, uninstaller" -ForegroundColor Cyan
    $windowsDir = Split-Path -Parent $ScriptPath
    $inst = Join-Path $TestHome 'Install Dir'      # a space on purpose: paths must survive quoting
    $startup = Join-Path $TestHome 'Startup'
    $installer = Join-Path $windowsDir 'Install.ps1'
    $uninstaller = Join-Path $windowsDir 'Uninstall.ps1'
    function Count-InstalledDaemons { @(Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -and $_.CommandLine.Contains('-Daemon') -and $_.CommandLine.Contains($inst) }).Count }

    [void](& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $installer -InstallDir $inst -StartupDir $startup -NoStart 2>&1)
    foreach ($f in 'BrightnessOverlay.ps1', 'Uninstall.ps1', 'brightness.cmd', 'config.example.json') {
        Assert-That (Test-Path (Join-Path $inst $f)) "installed $f"
    }
    $vbsFile = Join-Path $startup 'Brightness Overlay.vbs'
    Assert-That (Test-Path $vbsFile) 'login launcher (.vbs) created'
    $vbs = Get-Content -LiteralPath $vbsFile -Raw
    Assert-That ($vbs.Contains($inst) -and $vbs.Contains('-StateDir')) 'launcher points at the installed script and settings folder'

    # Run the launcher the way Windows does at login, with test hotkeys so nothing conflicts.
    '{ "increaseHotkey": "Ctrl+Alt+Shift+PageUp", "decreaseHotkey": "Ctrl+Alt+Shift+PageDown" }' | Set-Content -LiteralPath (Join-Path $inst 'config.json') -Encoding ASCII
    Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\wscript.exe') -ArgumentList ('"{0}"' -f $vbsFile)   # not -Wait: the overlay is its child and never exits
    $deadline = [DateTime]::Now.AddSeconds(25)
    while ([DateTime]::Now -lt $deadline -and (Count-InstalledDaemons) -eq 0) { Wait-Pump 250 }
    Wait-Pump 1500
    Assert-That ((Count-InstalledDaemons) -eq 1) 'the login launcher starts exactly one overlay' "found $(Count-InstalledDaemons)"
    $status = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $inst 'BrightnessOverlay.ps1') -Status -StateDir $inst 2>&1 | Out-String
    Assert-That ($status -match 'Running') 'installed copy reports the overlay as running' $status

    $cmdOut = & cmd.exe /c ('set "BRIGHTNESS_OVERLAY_HOME={0}" && "{1}" 70' -f $inst, (Join-Path $inst 'brightness.cmd')) 2>&1 | Out-String
    Assert-That ($cmdOut -match 'Brightness 70%') 'brightness.cmd with a bare number sets that level' $cmdOut

    [void](& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $installer -InstallDir $inst -StartupDir $startup -Launcher shortcut -NoStart 2>&1)
    $entries = @(Get-ChildItem -LiteralPath $startup | ForEach-Object Name)
    Assert-That ($entries.Count -eq 1 -and $entries[0] -eq 'Brightness Overlay.lnk') 're-install with -Launcher shortcut leaves exactly one login entry' ($entries -join ', ')
    Assert-That ((Get-Content (Join-Path $inst 'level.txt') -Raw).Trim() -eq '70') 're-install keeps your saved level'
    Assert-That (Test-Path (Join-Path $inst 'config.json')) 're-install keeps your config.json'

    [void](& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $uninstaller -InstallDir $inst -StartupDir $startup 2>&1)
    Wait-Pump 500
    Assert-That ((Count-InstalledDaemons) -eq 0) 'uninstall stops the overlay'
    Assert-That (-not (Test-Path $inst)) 'uninstall removes the install folder'
    Assert-That (@(Get-ChildItem -LiteralPath $startup -ErrorAction SilentlyContinue).Count -eq 0) 'uninstall removes the login launcher'
}
catch {
    $script:Fail++
    Write-Host "  FAIL  test run aborted: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host $_.ScriptStackTrace -ForegroundColor DarkRed
}
finally {
    try { [void](Invoke-Overlay @('-Stop')) } catch { }
    if ($inst) { try { [void](& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $ScriptPath -Stop -StateDir $inst 2>&1) } catch { } }
    foreach ($b in $boxes) { try { $b.Close(); $b.Dispose() } catch { } }
    Remove-Item -LiteralPath $TestHome -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item Env:\BRIGHTNESS_OVERLAY_HOME -ErrorAction SilentlyContinue
}

Write-Host ("`nResult: {0} passed, {1} failed" -f $script:Pass, $script:Fail) -ForegroundColor $(if ($script:Fail -eq 0) { 'Green' } else { 'Red' })
exit $script:Fail
