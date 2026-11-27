@echo off
rem Double-click to install Brightness Overlay for the current user (no admin rights needed).
rem Runs Install.ps1 with the execution policy bypassed for this one run only.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Install.ps1" %*
echo.
rem Keep the window open only when launched by double-click, not from an open terminal.
echo %cmdcmdline% | find /i "%~nx0" >nul && pause
