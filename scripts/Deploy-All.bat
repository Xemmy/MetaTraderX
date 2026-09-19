@echo off
rem ALL-IN-ONE -- does steps 1 and 2 for you in the right order (update +
rem restart vps_bridge, then copy BridgeEA.ex5 to every terminal, never
rem stopping them). Use this instead of running 1_Restart-Bridge.bat and
rem 2_Deploy-EA.bat separately. No flags needed.
setlocal
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0deploy-all.ps1" %*
echo.
pause
