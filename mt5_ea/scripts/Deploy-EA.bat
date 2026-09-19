@echo off
rem Double-click this to copy the compiled BridgeEA.ex5 into every detected
rem MT5 terminal. No flags needed -- see deploy-ea.ps1 for what it does.
rem This never stops or closes MetaTrader 5.
setlocal
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0deploy-ea.ps1" %*
echo.
pause
