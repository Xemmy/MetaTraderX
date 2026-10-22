@echo off
rem STEP 0 -- run this ONCE on a fresh machine. Double-click it: it installs
rem Node.js and OpenSSL if missing, creates .env (random secrets), a TLS
rem certificate, the firewall rule and your first app access token, and walks
rem you through the few manual steps (press Enter after each). Safe to
rem re-run; it never overwrites an existing .env or certificate.
rem Right-click > "Run as administrator" lets it create the firewall rule
rem for you. Extra flags are passed through, e.g. -PublicHost 203.0.113.10
setlocal
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0setup-windows.ps1" %*
echo.
pause
