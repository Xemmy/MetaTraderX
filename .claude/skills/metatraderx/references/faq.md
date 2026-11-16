# FAQ, capabilities and limits, roadmap

## Contents
- Capability questions
- Things that are deliberately absent
- Version and change workflow
- Open roadmap (where to look)

Verify against the code before answering. The answers below were correct when written, so grep before you rely on one.

## Capability questions

**Can the app change the EA's chart symbol (e.g. EURUSD → XAUUSD)?**
Not at runtime. The chart symbol is fixed at terminal launch (`ADD_ACCOUNT.chartSymbol`, default EURUSD, or `run-headless.ps1 -Symbol`). `RESTART_TERMINAL` reuses the stored one. The EA calls `ChartSetSymbolPeriod` only to fix broker suffixes (EURUSD → EURUSDm) once. Orders and deploys can target any symbol regardless; only chart-bound analysis (`MARKET_REGIME`, periodic `MTF_STRUCTURE`) depends on it. Today's workarounds are re-adding the account with another `chartSymbol`, changing the chart by hand, or relaunching with `run-headless`. Adding a real switch would be a new wire command (wire-command skill). The EA re-runs OnDeinit/OnInit on a symbol change, so it must be safe with open baskets.

**Does MT5 run headless? Does it use less CPU?**
No true headless mode exists. `run-headless.ps1` and the bridge's provisioner start a **minimized** terminal that is already logged in with the EA and preset loaded. CPU and RAM use are about the same as a visible terminal, and each account is a separate terminal process.

**How do I issue a JWT?**
On the VPS, in `vps_bridge/`, run `npm run issue-token -- --sub <device> [--days N] [--accounts id,id]`, then paste the printed token into the app. `setup-windows.ps1` mints the first one. The bridge's `.env` must hold the real `JWT_SECRET`.

**What is the "other token" (HMAC secret) and why both?**
The HMAC secret is a shared key that signs every message (integrity, freshness, anti-replay). The JWT authenticates the connection (device identity, expiry, account scope). Each covers what the other can't. See `security.md`.

**Can one terminal trade several accounts?** No. It's one account per terminal, and the bridge routes by `accountId`.

**Does it work on netting accounts?** It partly works. Tranches, Rescue Hedge and Profit Cycle need hedging, the EA warns at OnInit, and `ACCOUNT_INFO.hedgingSupported` gates the UI.

**Can the AI assistant place trades?** No. It can *propose* EA settings changes (bridge 1.32.0 / app 2.57.0, flag off by default) as a confirm card the trader must Apply; proposals are data and no assistant code reaches a send path. Its lookups are read-only by construction: its only tools are bridge-side lookups (`assistant/tools.ts`) that read caches and the trade journal, and there is no wire path from an answer to a command.

**Can the bridge run on Linux and MT5 elsewhere?** The bridge itself runs anywhere with Node ≥ 20. Terminal provisioning and the scripts are Windows-only. The EA must reach the bridge over loopback (or a widened `TCP_HOST`/`TCP_ALLOWED_IPS` on a private network).

**Is there a backtest path?** Yes, the MT5 Strategy Tester. Use `InpTesterAutoTrade`, `InpNsTesterDeploy` or `InpSwTesterDeploy`. Grid X has no synthesized trigger.

**Telegram signal copying?** Only the parser exists (`vps_bridge/src/signals/`), and it is unwired by design. See `docs/TELEGRAM_SIGNALS_PLAN.md`.

**Notifications while the phone is off?** Only from the bridge, via Telegram or Discord (`TELEGRAM_BOT_TOKEN`/`TELEGRAM_CHAT_ID` or `DISCORD_WEBHOOK_URL`): EMERGENCY_HALT, terminal disconnect, and the trader's own price/trend/P&L alert rules. Those rules are synced from the app (`SYNC_ALERT_RULES`) and evaluated on the bridge (`vps_bridge/src/alerts/`), so they fire with the app closed; without a channel configured, they only reach the app (`ALERT_FIRED`) while it's connected.

## Things that are deliberately absent

- An order without a stop loss.
- A "force" flag for capital-protection guards. Only `MARKET_REGIME_TRENDING` is overridable.
- Wire fields for hedge `side`/`volume`, an `adxMax` for Profit Cycle, or `magicOffset` in SET_EA_CONFIG.
- Using `MTF_STRUCTURE` for any guard or automatic entry.
- CVD/order-flow readings, because MT5 has no aggressor data.
- DLL imports and `CTrade` in the EA.
- An in-app login or registration endpoint. Tokens are provisioned out-of-band.
- Per-token JWT revocation.

## Version and change workflow

- Bump each changed component in the same commit: `vps_bridge/package.json` + `config.ts` `BRIDGE_VERSION`, `BridgeEA.mq5` `#property version "x.xx"`, `android_app/pubspec.yaml` `x.y.z+build`.
- Wire changes go schema → validator → Dart model → EA parser (wire-command skill). A breaking change needs the bridge and app deployed together.
- Develop on `claude/trade-manager-ecosystem-ydk7np`. CI gates bridge (typecheck/lint/test), EA (desk-check) and app (analyze/test on PRs).

## Open roadmap (where to look)

- `docs/DISCIPLINE_AND_INSIGHT_PLAN.md`: **the plan in progress** (approved 2026-11-16). Seven bridge and app steps, no EA change: equity history, a trading plan enforced on the bridge (daily and weekly loss limits, entries per day, pause after losses, trading hours, risk per order, commitment lock), then Performance and Review screens and a daily report. Its status table says which steps are done.
- `next.md`: the current audit and checklist. §7 covers EA safety fixes (many open: Z-VWAP lifecycle and persistence, grid id exhaustion after about 100 deploys, EXECUTE_ORDER SL-side check, …). §8 covers bridge safety (unauthenticated EA INIT, plaintext terminal passwords, guard gaps). §9 covers the app. §10 covers large-file splits. §11 covers tooling (`check_wiring.py --all` is broken).
- `docs/USABILITY_ROADMAP.md`, `docs/MANUAL_ENTRY_IDEAS.md`, `docs/TELEGRAM_SIGNALS_PLAN.md`: future features.
- `docs/AI_ASSISTANT_SETTINGS_PLAN.md`: next up. The AI Assistant proposes EA settings changes ("auto sl 1%", "auto tp 30 pips", kill switch, breakeven, …) as confirm-then-apply cards, plus a local command parser. Not started.
- `docs/NEWS_FEED_PLAN.md`, `docs/DRAWDOWN_AND_LOTCAP_PLAN.md`, `docs/MQL5_DESKCHECK_PLAN.md`, `docs/ANALYTICS_PROGRESSIVE_DISCLOSURE_PLAN.md`, `docs/PROFIT_CYCLE_ZONE_RESCUE_USABILITY_PLAN.md`: mostly completed plans, useful as design rationale.
- `docs/DESIGN_SYSTEM.md` + `docs/design/`: the app's visual system.
