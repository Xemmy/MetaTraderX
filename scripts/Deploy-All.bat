@echo off
rem ALL-IN-ONE -- pulls the latest repo, compiles BridgeEA.ex5 with
rem MetaEditor, rebuilds + restarts vps_bridge, then copies the fresh
rem BridgeEA.ex5 to every MT5 terminal (never stopping them). Stops before
rem touching anything running if the pull, compile or build fails. No flags
rem needed.
setlocal
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0deploy-all.ps1" %*
echo.
pause
