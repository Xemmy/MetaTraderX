@echo off
rem STEP 3 (optional) of the redeploy workflow -- only needed if MT5 isn't
rem already running after steps 1 and 2. Double-click this to launch MT5
rem with BridgeEA + a config preset already loaded. No flags needed --
rem uses run-headless.ps1's defaults (Standard Account preset, EURUSD,
rem M15). Edit the line below to change the defaults, or run
rem run-headless.ps1 directly from PowerShell for one-off custom flags.
setlocal
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0run-headless.ps1" %*
echo.
pause
