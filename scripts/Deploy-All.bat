@echo off
rem Double-click this to do the full redeploy: copy BridgeEA.ex5 to every
rem MT5 terminal (never stopping them), then update and restart vps_bridge.
rem No flags needed.
setlocal
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0deploy-all.ps1" %*
echo.
pause
