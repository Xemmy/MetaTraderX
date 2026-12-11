# Operations: setup, deploy, headless MT5, accounts

## Contents
- First-time setup (6 steps)
- Day-to-day redeploy scripts
- Headless MT5 (what it really is)
- Adding accounts from the app (terminal provisioning)
- Chart symbol handling
- Logs and troubleshooting

Sources: root `README.md`, `vps_bridge/README.md` (Setup, Updating, Adding accounts), `mt5_ea/README.md` (Setup).

## First-time setup

1. **Machine:** a Windows VPS running MT5 **and** the bridge on the same host, because the TCP hop is loopback.
2. **MT5:** log into the broker account. It must be a **hedging** account.
3. **EA:** run `mt5_ea\scripts\install-ea.ps1`, which copies `BridgeEA.mq5` + all `.mqh` into `MQL5\Experts` (optional `-MetaEditorPath` to compile). Then do the GUI-only steps: Tools > Options > Expert Advisors > enable Algo Trading, add `127.0.0.1` to the WebRequest list, and attach BridgeEA to a chart.
4. **Bridge:** run `vps_bridge\scripts\0_Setup-Bridge.bat` (`setup-windows.ps1`, as admin). It installs Node/OpenSSL, runs `npm install` and the build, generates `.env` with random HMAC/JWT secrets, creates a self-signed cert (`-PublicHost` for the SAN), opens the firewall, and mints the first token (`-DeviceId`). Options: `-RegisterStartupTask` (Scheduled Task `MetaTraderX-vps_bridge`), `-EnableBridgeControlPanel` (uses `npm run supervise`), `-RegenerateCert`, `-Unattended`.
5. **App:** install an APK from GitHub Releases (prerelease `android-apk-N`) or run `flutter build apk --release`.
6. **Connect:** enter `wss://<vps>:8443`, the HMAC secret and the JWT on the setup screen. The broker is auto-detected from `ACCOUNT_INFO`.

For production, put Nginx in front (443 → bridge WSS port) rather than exposing the dev port.

## Day-to-day redeploy scripts (none of them stop MT5)

| Order | Double-click | Script | Does |
|---|---|---|---|
| 1 | `vps_bridge\scripts\1_Restart-Bridge.bat` | `restart-bridge.ps1 -Rebuild` | `git pull` + `npm install` + `npm run build` + restarts the Scheduled Task or `npm start`/`supervise` process. `-Branch`, `-SkipPull`. |
| 2 | `mt5_ea\scripts\2_Deploy-EA.bat` | `deploy-ea.ps1` | Copies the compiled `BridgeEA.ex5` + sources to **every** detected terminal. Skips a terminal whose `.ex5` is locked by a live chart. |
| 3 (optional) | `mt5_ea\scripts\3_Run-Headless.bat` | `run-headless.ps1` | Launches a terminal with the EA + preset preloaded (see below). |
| all-in-one | `scripts\Deploy-All.bat` | `scripts/deploy-all.ps1` | Pull → compile EA (`compile-ea.ps1`, finds `metaeditor64.exe`) → rebuild/restart bridge → deploy `.ex5`. Stops on any failure before touching running processes. `-SkipPull`, `-SkipBridgeRebuild`, `-Ex5Path`, `-MetaEditorPath`. |

A running chart keeps the old EA until it is re-attached or the terminal restarts. Skipping the bridge rebuild leaves a stale `dist/`, which shows up as `INVALID_ENVELOPE … additional properties`.

## Headless MT5 (what it really is)

- **MT5 has no true headless mode.** `run-headless.ps1` writes a temporary `/config:` ini (`[Common]` login/server, `[StartUp]` Expert=BridgeEA, preset, Symbol, Period) and launches `terminal64.exe /config:<ini>` **minimized** (optionally with `/portable`), then deletes the ini.
- Parameters: `-Preset FTMO_Challenge|Standard_Account` (default Standard_Account), `-Symbol` (EURUSD), `-Period` (M15), `-Login`, `-Server`, `-Portable`, `-All`, `-TerminalDataPath`, `-TerminalExePath`.
- **Resource use is essentially the same as a visible terminal.** The terminal still processes ticks, charts and the EA. Minimizing only saves a little rendering. Each account is a full terminal process, so cost scales with the number of accounts.
- Algo Trading and the WebRequest allow-list can't be set via `/config:`, so they need a one-time GUI setup per terminal (or in the provisioning template).

## Adding accounts from the app (terminal provisioning)

- One terminal holds one account and MQL5 can't switch accounts, so a new account means a new terminal. `terminals/terminalProvisioner.ts` automates the `run-headless` approach from the bridge.
- One-time setup: install MT5 in **portable** mode to a template folder (e.g. `C:\MT5-Template`), enable Algo Trading, add `127.0.0.1` to the allow-list, copy `BridgeEA.ex5` in, close it, and set `TERMINAL_TEMPLATE_DIR` in `.env`.
- `ADD_ACCOUNT {login, server, password, preset, chartSymbol?, chartPeriod?}` clones the template to `TERMINALS_ROOT_DIR\<login>\`, copies the preset and the current `BridgeEA.ex5` (`TERMINAL_EA_DIR`), pre-sets Algo Trading, writes the ini, and launches `terminal64.exe /portable`. Progress arrives as `TERMINAL_STATUS` (cloning → configuring → launching → logging_in → running/failed). If no EA INIT arrives within `TERMINAL_LOGIN_TIMEOUT_MS` (120 s), the terminal is stopped and the add is undone.
- The broker does **not** need adding to the template (bridge 1.45+). On an add, unless the clone's own Journal shows a login to the server, `terminals/serverListDiscovery.ts` copies in a surer `config\servers.dat` from elsewhere on the VPS (read-only there); a retry after a failed add looks again. It looks at the template, `TERMINAL_SERVER_SOURCES`, other accounts' terminals and, unless `TERMINAL_SCAN_INSTALLED_TERMINALS=false`, installed MT5s (`%APPDATA%\MetaQuotes\Terminal\*`, `%ProgramFiles%\*`). The ranking is: Journal `authorized on <server>`, then the name in the list's bytes, then the broker's name in the install path. A list known to work is never replaced; restarts don't search. `server` may also be `host:port`, which needs no list. Copying servers.dat is a community workaround, not documented MT5 behaviour.
- **MT5 updates without the admin prompt** (bridge 1.46+). LiveUpdate can't be disabled; it installs a downloaded build at a terminal's next start and, under UAC, asks for administrator permission on the VPS desktop, so an unattended terminal waits. Two measures: (1) `terminals/programFileSync.ts` (`TERMINAL_SYNC_PROGRAM_FILES`, default on) copies the newest build found on the VPS (template or any account's terminal, compared by `terminal64.exe` FileVersion) into the template (only while it is closed and not being cloned) and into the terminal about to start, top-level `.exe`/`.dll` only, so a new build needs installing once per VPS, not per terminal; (2) opt-in `setup-windows.ps1 -RegisterStartupTask -RunElevated` (run as admin) registers the task with *Run with highest privileges*: the bridge and every terminal it starts are elevated, so no prompt at all. That is a security trade-off (the internet-facing bridge runs as admin) and is off by default. The bridge logs its rights at startup (`checkUpdatePermissions`), `restart-bridge.ps1` prints them, and a login timeout without admin rights mentions the prompt. Copying program files between MT5 installs is not documented by MetaQuotes; demo-test it first.
- `RESTART_TERMINAL {login, password?}` relaunches using the **stored** chart symbol and period. `LIST_MANAGED_TERMINALS` returns `MANAGED_TERMINALS` (`available:false` + `reason` if provisioning isn't set up). Registered terminals are relaunched at bridge startup.
- An unrestricted JWT is required. Limits: `MAX_MANAGED_TERMINALS` (10), `TERMINAL_MAX_REQUESTS_PER_MINUTE`. `ADD_ACCOUNT` is idempotent per login while the terminal runs or is starting; re-adding a managed account whose MT5 is down starts it with the new password/preset/chart, and one whose MT5 is open but not connected is refused with "use Restart with password".
- An EA that connects before its terminal has logged in reports account `0`; `tcpBridge.ts` leaves it unregistered (`awaiting_login`) until the EA reconnects under its real login.
- The app's Add account screen waits for the bridge's first answer (`submitAddAccount` in `managed_terminals_provider.dart`): refusals show inline with the form kept; a failed add's row offers Try again (pre-filled) and Dismiss.

## Chart symbol handling

- The chart symbol is fixed at launch: the `Symbol=` line in the ini, from `ADD_ACCOUNT.chartSymbol` (default EURUSD) or `run-headless -Symbol`.
- The EA's broker chart-symbol guard (`EnsureBrokerChartSymbol` in `BridgeEA.mq5`) runs once after login. If the chart symbol doesn't exist on the broker, it moves the chart to the broker's spelling (EURUSD → EURUSDm) with `ChartSetSymbolPeriod`, which re-runs OnDeinit/OnInit.
- **There is no command to switch the chart symbol at runtime** (e.g. EURUSD → XAUUSD). Orders can still target any symbol: `EXECUTE_ORDER` and the deploys carry `symbol`, and `SUBSCRIBE_SYMBOLS` streams any symbol. The chart symbol matters for chart-bound reads: `MARKET_REGIME` and the periodic `MTF_STRUCTURE`, which are only for the attached symbol.

## Logs and troubleshooting

- Bridge: console + `vps_bridge/logs/bridge.log`. Search for `Uncaught exception` / `Unhandled rejection`.
- EA: MT5 Experts tab, filtered by `InpLogLevel` (errors only by default). Raise the level while debugging.
- **EA won't connect:** check Algo Trading is on, `127.0.0.1` is allow-listed, and the bridge log shows "TCP bridge listening".
- **App stuck Disconnected:** check the URL is `wss://`, the HMAC secret matches exactly, the JWT is valid and the clocks are NTP-synced.
- **ACK green but nothing happens in MT5:** the type is probably missing from `forwardedToEa` or the EA's `HandleIncomingMessage`. Use the wire-command skill.
- **Critical paging** (phone off): set `TELEGRAM_BOT_TOKEN`/`TELEGRAM_CHAT_ID` or `DISCORD_WEBHOOK_URL`.
