@echo off
rem Double-click this to UPDATE and restart vps_bridge: git pull, npm
rem install, npm run build, then restart. No flags needed.
setlocal
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0restart-bridge.ps1" -Rebuild %*
echo.
pause
