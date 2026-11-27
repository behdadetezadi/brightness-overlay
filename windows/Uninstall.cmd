@echo off
rem Double-click to remove Brightness Overlay and restore normal screen brightness.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Uninstall.ps1" %*
echo.
echo %cmdcmdline% | find /i "%~nx0" >nul && pause
