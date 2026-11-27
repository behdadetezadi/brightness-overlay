@echo off
rem Command-line shortcut for BrightnessOverlay.ps1, so you do not have to type the long form.
rem   brightness 60        set 60 percent
rem   brightness -Stop     remove the overlay
rem   brightness -Status   is it running?
rem   brightness           (re)start at the last saved level
setlocal
set "ARGS=%*"
if "%~1"=="" goto run
rem A bare number means -Percent <number>.
for /f "delims=0123456789" %%A in ("%~1x") do if "%%A"=="x" set "ARGS=-Percent %*"
:run
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0BrightnessOverlay.ps1" %ARGS%
