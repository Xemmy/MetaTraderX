@echo off
rem STEP 1 of the redeploy workflow. Double-click this to UPDATE and
rem restart vps_bridge: git pull (whole repo), npm install, npm run build,
rem then restart. No flags needed. Run 2_Deploy-EA.bat next.
setlocal
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0restart-bridge.ps1" -Rebuild %*
echo.
pause
