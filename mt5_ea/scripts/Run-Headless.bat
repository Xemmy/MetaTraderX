@echo off
rem Double-click this to launch MT5 with BridgeEA + a config preset already
rem loaded. No flags needed -- uses run-headless.ps1's defaults (Standard
rem Account preset, EURUSD, M15). Edit the line below to change the
rem defaults, or run run-headless.ps1 directly from PowerShell for one-off
rem custom flags.
setlocal
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0run-headless.ps1" %*
echo.
pause
