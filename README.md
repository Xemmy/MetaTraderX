# MetaTraderX

[![vps_bridge CI](https://github.com/Xemmy/MetaTraderX/actions/workflows/vps-bridge-ci.yml/badge.svg?branch=claude/trade-manager-ecosystem-ydk7np)](https://github.com/Xemmy/MetaTraderX/actions/workflows/vps-bridge-ci.yml)
[![android_app CI](https://github.com/Xemmy/MetaTraderX/actions/workflows/flutter-ci.yml/badge.svg?branch=claude/trade-manager-ecosystem-ydk7np)](https://github.com/Xemmy/MetaTraderX/actions/workflows/flutter-ci.yml)
[![mt5_ea desk-check](https://github.com/Xemmy/MetaTraderX/actions/workflows/mt5-ea-ci.yml/badge.svg?branch=claude/trade-manager-ecosystem-ydk7np)](https://github.com/Xemmy/MetaTraderX/actions/workflows/mt5-ea-ci.yml)

A high-frequency trade position manager and execution ecosystem: an Android phone app talks to a
VPS-hosted relay, which talks to a MetaTrader 5 Expert Advisor over loopback TCP. See
[`CLAUDE.md`](CLAUDE.md) for the full architecture and security rules this repo follows.

```
Android app  <--WSS/TLS + HMAC-SHA256-->  vps_bridge  <--TCP (loopback, newline-JSON)-->  BridgeEA.mq5 (MT5 terminal)
```

## Repository layout

| Path | What it is | Docs |
|---|---|---|
| `mt5_ea/` | MQL5 Expert Advisor — lot splitting, FIBL, Chandelier trail, risk-based sizing. No compiler in CI, so `.github/workflows/mt5-ea-ci.yml` gates every change with a static desk-check instead (brace/paren balance, format-string arity, and four trading-safety invariants) | [mt5_ea/README.md](mt5_ea/README.md#desk-check-ci) |
| `vps_bridge/` | Node.js/TypeScript relay: WSS ↔ TCP, HMAC verification, heartbeats | [vps_bridge/README.md](vps_bridge/README.md) |
| `android_app/` | Flutter app: selectable designs, customizable Dashboard/Positions blocks, a vertical account list, selective copy trading with per-account sizing, grid lot splits (50/50, 33/33/33, ...) | [android_app/README.md](android_app/README.md) |
| `docs/` | Strategy playbook: what each strategy's evidence base is, how to deploy and backtest it, and what to expect | [docs/STRATEGY_PLAYBOOK.md](docs/STRATEGY_PLAYBOOK.md) |
| `docs/TELEGRAM_SIGNALS_PLAN.md` | Telegram signal copier (in progress): the Arabic/English word list the keyword parser reads signals with, and the build plan for reading channels and trading them on demo | [docs/TELEGRAM_SIGNALS_PLAN.md](docs/TELEGRAM_SIGNALS_PLAN.md) |
| `docs/design/` | Design system: the four designs × light/dark token architecture, blocks, the five-screen breakdown, and a React reference you can open and flip between light and dark | [docs/DESIGN_SYSTEM.md](docs/DESIGN_SYSTEM.md) |

## Setup, step by step

Each step says what you actually do, and what to expect if it worked.

### 1. Get a machine to run MetaTrader 5 + the bridge

Run MT5 and `vps_bridge` on the **same machine** — the bridge talks to the EA over `127.0.0.1`,
so they can't be on separate hosts (see step 4). MetaTrader 5 is Windows-native (it also has a
macOS build, and runs under Wine on Linux); most people use a Windows VPS. `vps_bridge` is
Node.js and runs the same way on any of those.

**Expect:** a machine with internet access, reachable from your phone, that stays running 24/7.

### 2. Log into MetaTrader 5 with your real broker account

Install MT5, log in with your Exness/FTMO/JustMarkets credentials — plain MT5 login, nothing in
this repo is involved yet.

**Expect:** the terminal's "Trade" tab shows your live balance/equity.

### 3. Install the EA — `mt5_ea/BridgeEA.mq5`

Run `mt5_ea\scripts\install-ea.ps1` — it finds your terminal's data folder, copies the file into
`MQL5/Experts`, and prints the remaining GUI-only steps (enable "Allow Algo Trading", allow-list
`127.0.0.1`, attach to a chart). See [mt5_ea/README.md](mt5_ea/README.md#setup) for the manual
steps if you'd rather not run a script, and for why the account needs to be in **hedging mode**
(the EA warns on `OnInit` if it isn't — multi-tranche positions require it).

**Expect:** an `OnInit` log line in the terminal's "Experts" tab with no netting-mode warning.
It'll keep retrying its connection every few seconds until step 4 is running.

### 4. Deploy `vps_bridge`

Double-click `vps_bridge\scripts\0_Setup-Bridge.bat` (right-click > *Run as administrator* so it can
open the firewall port). It installs Node.js and OpenSSL via winget if missing, runs `npm install`,
creates `.env` with random `HMAC_SECRET`/`JWT_SECRET`, generates a self-signed TLS cert (with a
proper SAN for your public IP/hostname), builds, mints your first app access token, and then walks
you through the manual steps (provider firewall, starting the bridge, filling in the app, installing
the EA), pausing for Enter after each. Pass `-RegisterStartupTask` to auto-start at logon. See
[vps_bridge/README.md](vps_bridge/README.md#setup) for the manual steps, and for production, put
it behind Nginx reverse-proxying port 443 → the bridge's WSS port (per `CLAUDE.md`'s stated
protocol) instead of exposing the dev port directly.

**Expect:** log lines for "TCP bridge listening" and "WSS server listening", then shortly after,
"EA connected" once the EA from step 3 finds it.

### 5. Get the Android app

Either build it yourself (`cd android_app && flutter build apk --release`) or grab the latest
prebuilt APK from this repo's **Releases** page — auto-published by
`.github/workflows/android-apk.yml` on every push to `android_app/**`. Look for the newest
`android-apk-N` tag (it's marked prerelease, so make sure "Show pre-releases" isn't filtered out
on the Releases page). Install it on your phone (you'll need to allow "install from unknown
sources" since it's not from the Play Store).

**Expect:** on first launch, a "Connect to your bridge" setup screen — not the dashboard yet.

### 6. Connect the app to your bridge

On that setup screen, enter the bridge's `wss://your-vps:8443`-style URL and the exact
`HMAC_SECRET` from step 4's `.env`. This is the only "account pairing" step in the whole
system — broker login and account/symbol detection all happen automatically once this is set.

**Expect:** the dashboard appears, the connection badge turns green ("Connected"), and within a
few seconds the account profile badge shows your real broker name (auto-detected from the EA,
never chosen manually) along with live balance/equity.

## Deployment scripts (VPS operations)

Once the ecosystem is set up per steps 1-6 above, these PowerShell scripts cover the recurring
day-to-day VPS operations -- redeploying a new EA build and updating the bridge -- without doing
each step by hand. Each has a matching `.bat` file next to it, numbered in the order you run
them: **double-click that, no commands or flags needed.** None of these ever stop, close, or
restart MetaTrader 5 itself.

| Step | Script | Double-click | What it does |
|---|---|---|---|
| 1 | [`vps_bridge/scripts/restart-bridge.ps1`](vps_bridge/scripts/restart-bridge.ps1) | `1_Restart-Bridge.bat` | **Updates** `vps_bridge` (`git pull` + `npm install` + `npm run build`) and restarts it, whether it's running as the Scheduled Task or a plain `npm start`/`npm run supervise` process. |
| 2 | [`mt5_ea/scripts/deploy-ea.ps1`](mt5_ea/scripts/deploy-ea.ps1) | `2_Deploy-EA.bat` | Copies the compiled `BridgeEA.ex5` (+ sources) into **every** detected terminal's `MQL5/Experts/`. Leaves every terminal running untouched; a terminal with the EA locked in a live chart is skipped with a warning instead of being force-closed. |
| 3 (optional) | [`mt5_ea/scripts/run-headless.ps1`](mt5_ea/scripts/run-headless.ps1) | `3_Run-Headless.bat` | Only needed if a terminal isn't already running after steps 1-2. Launches MT5 with `BridgeEA` already attached and one of `mt5_ea/configs/*.set`'s presets already loaded via `/config:` startup -- as close to "headless" as MT5 supports. `-All` launches every detected terminal. |
| all-in-one | [`scripts/deploy-all.ps1`](scripts/deploy-all.ps1) | `Deploy-All.bat` | The usual "ship a new build" workflow in one click: `git pull --ff-only`, compiles `BridgeEA.ex5` with MetaEditor ([`mt5_ea/scripts/compile-ea.ps1`](mt5_ea/scripts/compile-ea.ps1), auto-detected from each terminal's `origin.txt`), rebuilds + restarts `vps_bridge`, then copies the fresh `.ex5` to every terminal. A failed pull, compile or build stops it before anything running is touched. |

Each script has full `Get-Help`-style documentation -- run any of them with `-?` for every
parameter and a longer explanation of what it does and why.

## Adding more accounts from the app

Once step 1-6 work for one account, the bridge can also start more MetaTrader 5 terminals for you,
so further accounts are added from the phone (**Add account** under the account list) instead of
over RDP. That needs one portable MT5 "template" install set up by hand once. Brokers don't have
to be added to it: the bridge finds a server list on the VPS that knows the account's server, and
the server can also be entered as `host:port`. See
[vps_bridge/README.md](vps_bridge/README.md#adding-accounts-from-the-app). MT5 updates itself, and
under Windows' User Account Control each install asks for administrator permission on the VPS
desktop. The bridge copies the newest MT5 build it finds into each terminal before starting it, so a
new build is installed once per VPS rather than once per terminal. With
`0_Setup-Bridge.bat -RegisterStartupTask -RunElevated` (run as administrator) no prompt appears at
all, at the cost of running the bridge with administrator rights; see
[MetaTrader 5 updates](vps_bridge/README.md#metatrader-5-updates-without-the-administrator-prompt).

## Reconfiguring later

Tap the settings icon on the dashboard's app bar to re-enter the bridge URL/secret (e.g. after
moving to a new VPS) — saving reconnects automatically, no reinstall needed.

## Security notes (see `CLAUDE.md` for the full rules)

- Secrets live in `vps_bridge/.env` (never committed) and the Android app's secure on-device
  storage (never hardcoded, never baked into a shipped build) — never in source.
- Every WSS message is HMAC-SHA256 signed with a 3-second freshness window and replay protection.
- The EA and bridge both independently reject any order without a Stop Loss.
- The loopback TCP hop (bridge ↔ EA) has no TLS/HMAC by design — its trust boundary is "same
  machine," which is why steps 1/3/4 all happen on one host.

## Troubleshooting

- **Can't find the APK** — Releases are marked prerelease; check the Releases page's prerelease
  filter, or use the direct release URL. The Actions "Artifacts" tab won't have it (avoided
  because of Actions storage-quota limits — the APK is published as a Release asset instead).
- **EA won't connect** — confirm "Allow Algo Trading" is on and `127.0.0.1` is allow-listed
  (Tools > Options > Expert Advisors), and that `vps_bridge` is actually running (check its logs
  for "TCP bridge listening").
- **App stuck on "Disconnected"** — double-check the WSS URL uses `wss://` (not `ws://`) and the
  HMAC secret matches `vps_bridge`'s `.env` exactly, character for character.
