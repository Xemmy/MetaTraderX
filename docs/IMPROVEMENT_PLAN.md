# MetaTraderX improvement plan

Reviewed 2026-11-13 at bridge 1.32.0, EA 4.41, app 2.57.0+129 (commit `2990f20`).

> **2026-12-13:** a UI and automation review (`docs/UI_REVIEW_2026-12.md`) adds trade-safety and truthfulness findings and a backlog that builds on Phases 2 and 5 below. Its Tranche 1 landed in app 2.76.0 (see the log at the end).

## Context

This is the project's improvement roadmap. It comes from a review of the three tiers, the CI history on GitHub, and the last audit (`next.md`, 2026-10-18) checked against the code at the commit above. Line numbers are as of that commit.

Decisions already made:

- **MT5 password storage on the VPS is accepted.** The passwords sit on the same VPS that runs the terminals, so `TERMINAL_STORE_PASSWORDS_INSECURE` is not treated as a gap here.
- **User-facing work is a phase of its own.** Phase 2 covers GUI improvements and features that help the user, for the phone app and for the VPS operator.

What the review found:

1. **CI is red on two of three tiers and nothing is gated by it.**
   - App: 1 of 1,996 tests fails at HEAD, and the app CI job has failed on every push since at least 27 Oct. The APK workflow does not run tests, so prerelease APKs are still published from those commits.
   - EA: the desk-check fails at HEAD and has since EA 4.37 (`BridgeEA.mq5:2689`).
   - Bridge: green at HEAD, but a timing-dependent test failed the 1.32.0 commit.
2. **The October audit is stale and mostly still open.** Versions moved from 1.18 / 4.27 / 2.27 to 1.32 / 4.41 / 2.57. Nearly every "medium" trade-safety item is still in the code.
3. **The app is strong on trading controls and thin on helping the user.** Setup means typing three long secrets. There is no trade history beyond the last 50 events of the current session, no help centre, no settings search, no connection check, and no way to place a pending order from the ticket.
4. **The EA is never compiled in CI.** Every EA change ships unverified until you compile it by hand.
5. **Security gaps remain:** the EA's TCP handshake is unauthenticated, the WebSocket has no size limit, and `npm audit` reports one high-severity advisory.
6. **The largest files keep growing:** `BridgeEA.mq5` 5,968 → 6,401 lines and `wsServer.ts` 2,046 → 2,510 since the audit.

## Status

Nothing in this plan is started. Recommended order: Phase 0 and Phase 1A first, then Phase 1 and the first five items of Phase 2 side by side.
When an item lands, tick it here with the commit and the version it shipped in. `next.md` stays as the detailed October audit that Phases 1, 3 and 6 draw on.

## Phase 1A: grid range fix and strategy verification

Added 2026-11-13 after a report that a Grid deploy with a typed price range opened from the current price. The path app → bridge → EA was traced; only Grid X has been verified so far.

### Why the grid opens at the current price

**Cause 1 (most likely): "Re-anchor ladder at deploy" is on without the trader choosing it.**
- When `autoRecenter` is true the EA slides the whole ladder (both range edges, the outer SL and every TP) so the near edge sits on the live ask or bid (`mt5_ea/StrategyXGrid.mqh:741-764`). The typed prices only keep their width.
- The Scalp Grid one-tap preset turns this switch on (`strategy_x_grid_form.dart:334`). Typing a Range Start and Range End afterwards does not turn it off, and it stays on until the form is reset.
- The confirm dialog still prints the typed range, with one small extra line (`:1160`, `:1178`).

**Cause 2: a range on the far side of price cannot rest as pending orders.**
- The EA only places `BUY_LIMIT` / `SELL_LIMIT`, or a market order when a level is within one spread of price (`StrategyXGrid.mqh:970-995`). It never places `BUY_STOP` / `SELL_STOP`.
- So a BUY range above the price, or a SELL range below it, is not a valid limit ladder. Depending on the broker those legs are rejected or fill at once near the current price.
- Nothing in the EA checks the range against the live price before sending. The bridge only blocks a range that overlaps the price (`vps_bridge/src/risk/gridRiskGuard.ts:271`).

### Fix (app, EA; bridge only if the wire changes)

1. **App: never re-anchor silently** (`android_app/lib/features/dashboard/widgets/strategy_x_grid_form.dart`).
   - Editing Range Start or Range End by hand after a preset turns "Re-anchor ladder at deploy" off, with a one-line notice.
   - While the switch is on, show a warning under the range fields: "The EA will move this range to the current price".
   - The confirm dialog shows the range the EA will actually use (computed from the live bid/ask) when re-anchor is on, not the typed one.
   - Tests in `android_app/test/deploy_strategy_x_test.dart` and a form test.
2. **App: check the range against the live price before sending.** For BUY the whole range must be at or below the ask; for SELL at or above the bid (the form already has the live quote via `_liveMarket()`). Otherwise block with a plain message that names the fix.
3. **EA: reject instead of guessing** (`mt5_ea/StrategyXGrid.mqh`, `HandleDeployStrategyX`). With re-anchor off, reject a deploy whose levels sit on the wrong side of the live price for a limit order, with a logged reason and a `REJECTED` update. This only refuses; it opens nothing.
4. **App: show the result.** After deploy, the grid card lists the level prices the EA really placed (it already reports them in the grid status), so a moved ladder is visible at once.
5. **Decision for later, not built now:** support breakout grids (`BUY_STOP` / `SELL_STOP`) for a range on the far side of price. That is a new order type across all three tiers.

Versions: app minor bump, EA 4.42 or next. The EA change needs a MetaEditor compile and a demo deploy.

### Verify every strategy the same way

One pass per strategy, comparing what the form sends, what the schema allows and what the EA does with each field, and writing the result into this file as a table (field, sent, used, mismatch). Not done yet for any row except the Grid X deploy path above.

| Strategy | App form | EA file | Status |
|---|---|---|---|
| Grid X | `strategy_x_grid_form.dart` | `StrategyXGrid.mqh` (deploy, modify, recycle, dormant) | Deploy traced: two defects above. Modify, recycle and dormant not checked. |
| VWAP Fade Z | `strategy_z_vwap_form.dart` | `StrategyZ_VWAP.mqh` | Wire verified: all 6 schema fields are parsed by the EA. No price range involved. Lifecycle gaps stay in Phase 1 EA item 3. |
| Night Scalp N | `strategy_n_night_scalp_form.dart` | `StrategyN_NightScalp.mqh` | Wire verified: all 12 schema fields are parsed by the EA. Behaviour (entries, sizing) not traced. |
| Swing S | `strategy_s_swing_form.dart` | `StrategyS_Swing.mqh` | Wire verified: all 8 schema fields are parsed by the EA. Behaviour not traced. |
| Max Lot Ladder | `max_lot_ladder_form.dart` | `MaxLotLadder.mqh` | Wire verified: all schema fields parsed by the EA except `overrideGuard`, which the bridge consumes. Behaviour not traced. |

For each: prices used as typed or moved, direction and side rules, lot sizing against the risk the form previews, what the confirm dialog says against what is sent, and what a restart keeps. Mismatches become Phase 1A items; the rest are recorded as verified.

### Done when

- A demo Grid deploy with re-anchor off places its pending orders exactly at the typed levels.
- With re-anchor on, the dialog shows the moved range and the placed levels match it.
- A range on the wrong side of price is refused in the app and, independently, by the EA.
- `python3 mt5_ea/scripts/deskcheck.py mt5_ea/*.mqh mt5_ea/*.mq5` and `flutter test` pass.

## Phases at a glance

| Phase | Goal | Size | Needs you (Windows / MT5) |
|---|---|---|---|
| 0 | CI green and gating | about a day | No |
| 1 | Close trade-safety gaps (EA and bridge) | large | Yes: compile and demo run per EA item |
| 2 | GUI improvements and user help | large, item by item | Only to try each APK |
| 3 | Security hardening | small to medium | Partly (EA handshake) |
| 4 | Reliability and operations | medium | Partly (deploy script, VPS) |
| 5 | Verification infrastructure | medium | One-off CI setup |
| 6 | Maintainability | large, incremental | Compile after each EA split |

Phases 1 and 2 run side by side. EA safety items wait on your compile and demo run; Phase 2 items are mostly app-only and are verified by CI and by you on the phone.

## Phase 0: make CI green and make it gate

- **EA desk-check.** `mt5_ea/BridgeEA.mq5:2689` passes 12 arguments to a `StringFormat` with 11 specifiers: the `RECTANGLE_LABEL` count has no `%d`. The block is a temporary debug histogram whose own comment says to remove it. Delete it, or add the `%d`. EA → 4.42.
- **App test (FIXED in app 2.58.1).** The failing test was `ea_config_test.dart` 'the hedge stop field is labelled as the last resort'; a plain-language rewrite had dropped the wording from the label and helper in `ea_config_clamps.dart`. Original note:  Find the failing test in CI run `42480529566` (job `analyze-and-test`, the `❌` line) and fix it. I could not read the full log from this session, and Flutter is not installed here, so CI verifies the fix.
- **Bridge flaky test.** `vps_bridge/test/terminalProvisioner.test.ts`, "server list refresh" (about line 693): the template file gets mtime "now" right after the clone was copied, so "newer than" depends on timing. Give the template a clearly newer mtime.
- **`npm audit fix`** in `vps_bridge/` for the `fast-uri` advisory (pulled in by `ajv`).
- **Gate the APK (dropped).** The owner deliberately moved analyze and test out of `android-apk.yml` so they cannot hold the APK back (comment in the workflow). Left as is; red CI is made visible by badges instead. Original note:  Run `flutter analyze` and `flutter test` in `.github/workflows/android-apk.yml` before the build, so a failing commit publishes nothing.
- **Fix `check_wiring.py --all` (DONE 2026-12-13).** Reimplemented as `scripts/check_wiring.py` with a self-test (`scripts/test_check_wiring.py`); `vps-bridge-ci.yml` runs both. Original note: (`.claude/skills/wire-command/scripts/`). It cannot parse `MessageType = (typeof MESSAGE_TYPES)[number]` in `types.ts` and flags every command. Then run it in `vps-bridge-ci.yml`.
- **README status badges** for the three CI workflows, so red is visible.

## Phase 1: trade-safety gaps

A bug here costs real money, so each item is one commit with its own version bump. Every EA item needs your MetaEditor compile and a demo or Strategy Tester run before it goes live.

### EA (`mt5_ea/`)

1. **Atomic state files.** `WriteStateFile` (`Common.mqh:78`) truncates in place; a crash mid-write corrupts grid, order-group, standing-strategy and EA-config state. Write a `.tmp` file, then `FileMove` with `FILE_REWRITE`.
2. **State lost on restart.** Rescue slots, Profit Cycles, the grid `trailingStop` opt-in and Z-VWAP deploys are not persisted. `g_killSwitchFrozenHosts` is cleared in `OnInit` (`BridgeEA.mq5:1230`) and never rebuilt from the hedge magics.
3. **Z-VWAP lifecycle** (`StrategyZ_VWAP.mqh`): no stop handling, duplicate `deployId` accepted, no cap, ATR handle never released, `g_zVwapSeq` resets.
4. **`EXECUTE_ORDER` stop checks.** SL/TP side and broker stops level are only checked with `reanchorStops`. Check always. Make `BrokerModifySlTpAsync` normalize prices and check stops and freeze levels for all callers, and mark FIBL applied only when the modify succeeds.
5. **`REVERSE_ALL`** (`BasketManager.mqh`): an SL at breakeven gives zero distance, so the reversal is rejected after the close. It also skips `ApplyLotCap` and reverses grid and Profit Cycle legs.
6. **Grid id space.** `++g_gridSeq` (`StrategyXGrid.mqh:766`) runs into the next magic band after about 100 lifetime deploys (documented at `:1205`). Add a deploy-time check or wrap.
7. **Lot sizing.** `BridgeEA.mq5:3744`, `:4385` and `StrategyXGrid.mqh:846` use `SYMBOL_TRADE_TICK_VALUE`. Switch to the existing `MoneyPerPriceUnitLoss` (`Common.mqh:55`).
8. **Auto-Strategy off** also disables time exits on positions that are already open.
9. **JSON extractors.** `JsonExtractNumber` (`BridgeEA.mq5:6288`) reads `null`, `true` or text as 0, and the extractors match the first key anywhere in the line. Scope them to the payload object.
10. **Unknown message types** are dropped silently (`BridgeEA.mq5:3152`). Log them and send an error ACK.
11. **Timer starvation.** Under heavy grid load the EA misses bridge heartbeats (incident 2026-10-30, §2; only mitigated by a longer timeout). Profile the `OnTimer` path and move the heavy sweeps to a slower cadence.

### Bridge (`vps_bridge/`)

1. **Guard coverage.** `PRE_TRADE_GUARDED_TYPES` (`src/ws/wsServer.ts:198`) leaves out `REVERSE_ALL`, `ACTIVATE_DORMANT_GRID`, `ENABLE_AUTO_STRATEGY` and `RESCUE_HEDGE`, so they bypass the drawdown and daily-loss guards. Decide per type, then add boundary tests like the existing `test/*Guard*.test.ts`.
2. **Daily-loss tracker is memory-only** (`src/risk/gridRiskGuard.ts`). A bridge restart resets the day's loss. Seed it from the trade journal at startup.
3. **EA frames are not validated.** `ACCOUNT_INFO` and `TRADE_UPDATE` feed the guards, but their schemas only run on app-sent frames (`src/schemas/validator.ts`). Validate what the EA sends.
4. **Routing test.** Add a test that every `MESSAGE_TYPES` entry is forwarded or handled locally (`src/relay.ts`). Today an unrouted type ACKs green.
5. **Z-VWAP loss guard** is keyed by `deployId` only; key it by account and `deployId`.
6. **Critical alerts.** `criticalEventNotifier.ts` records the dedupe time before sending, so a failed halt alert never retries. Record it after a successful send.

## Phase 2: GUI improvements and user help

Each item states what the app has today, so nothing here duplicates an existing feature. Sizes: S is about a day, M is a few days, L is a week or more. Every item ships behind the existing feature-flag catalog (`core/settings/feature_flag_catalog.dart`) where it adds a screen, and comes with tests in `android_app/test/`.

### Start with these five

1. **Trade history and performance screen (M; app, small bridge change).**
   Today the only stats are a session window: the last 50 trade events, empty on every launch (`core/utils/session_trade_stats.dart`). The bridge already keeps a journal and serves `GET_TRADE_HISTORY`, and the app never calls it.
   Add a History screen under Analytics: closed trades with filters (date, symbol, strategy), totals, win rate, average win and loss, P&L by day and by symbol, and CSV export. Reuse the chart widgets in `lib/widgets/charts/`.
2. **Easy pairing and a connection check (M; app and bridge script).**
   Today the Setup screen asks for a WSS URL, a 64-character HMAC secret and a JWT, typed or pasted one by one (`features/onboarding/screens/setup_screen.dart`).
   - Have `npm run issue-token` and `setup-windows.ps1` print one connection string, and optionally a QR code, that the Setup screen accepts in a single paste or scan. The scanner package must be checked on pub.dev before it is added.
   - Add a "Check connection" button that reports each step in plain words: server reached, certificate valid, token accepted, signature accepted, phone clock in sync, MT5 terminal connected. Today a failure shows one formatted error (`connection_error_formatter.dart`), and a phone clock more than 3 s off rejects every command with a generic message.
3. **Help centre and glossary (M; app).**
   Today help is scattered: `FeatureInfoIcon` bottom sheets in 22 files, and nothing to browse or search.
   Add a Help screen that lists every feature and term (tranches A/B/C, FIBL, Chandelier, Rescue Hedge, Profit Cycle, kill switch, market regime, each strategy) with a short explanation and an example. Move the info-icon texts into one catalog so the icon and the Help screen show the same words. Source material is already in `docs/STRATEGY_PLAYBOOK.md` and the READMEs.
4. **Settings search, "changed" markers and reset (M; app).**
   Settings holds five collapsible groups and an EA Tuning section of about 2,400 lines, with no search.
   Add a search box that jumps to a setting, a marker on every value that differs from its default, and "reset this section". The same deep links let error and blocked-order messages offer "Open this setting".
5. **Readable at any text size, and smoother (M; app).**
   The repo's own UI audit (`.claude/skills/flutter-ui/scripts/flutter_ui_audit.py`) reports 23 critical and 177 warning findings: 35 hard-coded font sizes that ignore the phone's text-size setting, 8 listener-plus-`setState` full rebuilds, and 14 long lists built eagerly. Screen-reader labels (`Semantics`) exist in only 11 of 295 files.
   Fix the criticals, replace fixed font sizes with theme styles, and add widget tests that render the main screens at 1.3× and 1.6× text scale without overflow.

### More functions for the trader

6. **Pending orders from the ticket (L; all three tiers).** The app can modify and cancel pending orders but cannot place one: `PLACE_PENDING` exists in no tier. `docs/MANUAL_ENTRY_IDEAS.md` §4 ranks it first. A stop loss stays mandatory. Use the wire-command skill.
7. **Context on the order ticket (S to M; app).** Show the market-regime badge and offer SL/TP prefill from the structure map on the ticket. Both are already on the device (`MANUAL_ENTRY_IDEAS.md` #48, #49). Re-check that doc's #13, #56 and #68 against app 2.55.0, which fixed part of them.
8. **Ask the assistant how the app works (S; bridge).** The assistant's prompt (`vps_bridge/src/assistant/promptBuilder.ts`) has account data but no knowledge of the app's own features. Give it the glossary from item 3, so "what does Rescue Hedge do?" and "why was my order blocked?" get correct answers. It stays read-only.
9. **"What's new" and About (S; app, small bridge change).** After an update, show a short sheet naming new features, with a switch for those that are off by default (Rescue Hedge, Profit Cycle, Assistant, New look). Add an About row with the app, bridge and EA versions; no screen shows them today.
10. **First-run checklist on the Dashboard (S; app).** Connected → account added → risk limits reviewed → first order. It disappears when complete.
11. **Demo mode (M; app).** Explore every screen with sample data and no bridge. It helps a new user learn safely and makes screenshots and widget tests easier.
12. **Tablet and landscape layout (M; app).** Only 5 files adapt to width. On a wide screen, show positions and the ticket side by side.
13. **Home-screen widget (M; app, native Android).** Equity, today's P&L and connection state without opening the app.
14. **Translations (M to L; app).** All text is hard-coded English and there is no localization setup. Extract the strings so the app can be translated, including right-to-left languages. Do this only if you want another language.
15. **Runtime chart-symbol switch (M; all three tiers).** Today changing the EA's chart symbol means re-adding the account.

### Help for you as the VPS operator

16. **`npm run doctor` (S; bridge).** One command that checks the `.env` (no placeholder secrets, files exist), the TLS certificate and its expiry date, free ports, a writable data folder, and which terminals are connected, and prints the fix for each failure. Nothing like it exists today.
17. **Certificate-expiry warning (S; bridge).** The bridge does not check when its TLS certificate expires. Warn in the log and through Telegram or Discord 14 days ahead.
18. **Telegram signals** stay blocked on you: `docs/TELEGRAM_SIGNALS_PLAN.md` needs 5 to 10 real channel messages before the next step.

## Phase 3: security

Password storage on the VPS is excluded (see "Decisions already made").

1. **Authenticate the EA handshake.** Any local process can send `INIT` with an `account_id`, replace the real EA and inject frames (`src/tcp/tcpBridge.ts:345-402`). Add a shared secret (EA input plus bridge env), compared in constant time, and bound the `account_id` length. This is a wire change: use the wire-command skill.
2. **Size limits and backpressure.** Set `maxPayload` on the WebSocket server (the `ws` default is 100 MiB) and check `bufferedAmount` before sends. Same for TCP `socket.write`.
3. **HMAC details** (`src/security/hmac.ts`): add a nonce `pattern` so dots cannot make the canonical string ambiguous, and reject odd-length hex signatures.
4. **App.**
   - Hide "Allow insecure certificates" in release builds (`setup_screen.dart:152`).
   - App Lock: replace the single salted SHA-256 with PBKDF2 (the `cryptography` package is already a dependency), add an attempt limit, and fail closed on a storage error (`app_lock_providers.dart`).
   - Set `FLAG_SECURE` and `android:allowBackup="false"`.
   - Open news links only for `http`/`https` (`news_rows.dart:110`).
5. **APK signing.** `ci-release.keystore` and its password are committed (`android/app/build.gradle.kts:63-66`), so anyone with repo access can sign an APK that installs over yours. Set the `ANDROID_KEYSTORE_BASE64` secrets the workflow already supports and remove the fallback. This costs one reinstall.
6. **`.env.example` drift.** It sets `HMAC_MAX_SKEW_MS=15000` while the code default is 3000, and lacks `MIN_FREE_MARGIN_RATIO_PERCENT` and `MAX_ZVWAP_CONSECUTIVE_LOSSES`. Add a test that every key read in `config.ts` appears in `.env.example`.

## Phase 4: reliability and operations

1. **App reconnect.** A failed connect runs `_handleDisconnect` twice; add jitter. Reconnect on resume only after a real `paused` (`main_screen.dart`). Show the lock screen as an overlay instead of replacing `MainScreen` (`app.dart:87`), so forms survive a lock.
2. **Trade journal** (`src/persistence/tradeJournal.ts`): synchronous append and full-file read on the order path, no rotation, write errors swallowed. Make it async, rotate monthly, surface errors, and rate-limit `GET_TRADE_HISTORY`. Do this before Phase 2 item 1 starts reading it from the app.
3. **Health and metrics.** The bridge has no health endpoint. Add a localhost-only one with connected terminals, clients, guard rejections, missed heartbeats and last-frame age, for the supervisor to poll. Upgrade `@sentry/node` from v7.
4. **Version handshake.** No tier reports its version to another. Have the EA and app send theirs, and have the bridge warn below a minimum. This also feeds the About row in Phase 2 item 9.
5. **Deploy script.** `scripts/deploy-all.ps1` restarts the bridge before copying the EA, so running terminals keep the old EA. Reorder it and finish with a smoke check that each terminal reconnected.
6. **Backups.** Schedule a nightly copy of `vps_bridge/data/` (terminal registry, alert rules, journal).

## Phase 5: verification infrastructure

1. **Compile the EA in CI.** `mt5_ea/scripts/compile-ea.ps1` already drives MetaEditor's command line. Try it on a `windows-latest` runner with a silent MT5 install; if that proves unreliable, use a self-hosted runner on the VPS.
2. **Shared wire fixtures.** Keep one JSON sample per message type. Bridge tests validate each against the schema, Dart tests parse the same files into the models, and `check_wiring.py` confirms the EA has a handler. This catches three-tier drift, which today fails silently.
3. **App test gaps** (from the audit): real `WebSocketService` reconnect, App Lock, `command_bar_screen`, `strategy_x_grid_form`, `position_group_card`, `copy_trade_ui`.
4. **Stricter static checks.** Type-check `test/` and `scripts/` in the bridge and turn on `noUncheckedIndexedAccess`. Add the Dart lints `unawaited_futures`, `discarded_futures`, `cancel_subscriptions` and `close_sinks` (`analysis_options.yaml` adds none today).
5. **CI hygiene.** Bridge CI runs Node 20 while development uses 22, and the logs warn that the Node 20 actions are deprecated. Align the versions and update the actions.
6. **Release smoke checklist** for the Strategy Tester, using the presets in `mt5_ea/configs/`.

## Phase 6: maintainability

- **Split the largest files along the seams the audit already mapped** (`next.md` §10). Pure moves, one file per commit, tests and desk-check after each.
  - `wsServer.ts` (2,510) → telemetry cache, guard pipeline, read handlers, account scope.
  - `BridgeEA.mq5` (6,401) → kill switch, transport, JSON, tranches, trade ops. Turn the 395-line `HandleIncomingMessage` chain (`:2759-3153`) into a table.
  - `RescueHedge.mqh` → move EA-wide config into its own file.
  - `dashboard_notifier.dart` (2,412) and `ea_tuning_section.dart` (2,464) → one file per concern. Split `ea_tuning_section.dart` before Phase 2 item 4 touches it.
- **Remove repetition.** The "waiting for EA write" timer is repeated about 9 times in the settings sections, and the bridge has five different "which account" rules.
- **Dependencies.** ESLint 8 → current flat config, Vitest 2 → current, Riverpod 2 → 3, `flutter_local_notifications`, `local_auth`. Remove `cupertino_icons` and the dead code the audit lists.
- **Branching.** The remote has one branch and every commit lands on it directly. Create `main` as the released line with required checks, merge by pull request, and keep a short changelog per component.

## Housekeeping

- Move completed plans to `docs/archive/` and refresh the `USABILITY_ROADMAP.md` status board.
- Delete `mt5_ea/report.txt` and gitignore it.
- Add a changelog to `mt5_ea/README.md`, which stops at 4.23.
- On the VPS, delete the leftover `vps_bridge/device-token-for-app.txt` (incident doc).

## Rules for every item

- Bump the version of each component touched, in the same commit (`CLAUDE.md`).
- Wire changes go schema → validator → Dart model → EA parser, using the wire-command skill.
- A tuning or guard change may only refuse future actions; it never opens or closes positions.
- Dart changes come with tests in `android_app/test/`, use theme tokens and never a raw colour, and follow `docs/DESIGN_SYSTEM.md`.
- Help text never states how passwords or secrets are stored; the existing tests guard this.

## Verification

```bash
# Bridge
cd vps_bridge && npm run typecheck && npm run lint && npm test && npm audit --omit=dev

# EA (static only; compile in MetaEditor, then demo or Strategy Tester)
python3 mt5_ea/scripts/test_deskcheck.py
python3 mt5_ea/scripts/deskcheck.py mt5_ea/*.mqh mt5_ea/*.mq5

# Protocol wiring
python3 scripts/test_check_wiring.py && python3 scripts/check_wiring.py --all

# App (in CI, or locally with Flutter)
cd android_app && flutter analyze && flutter test
python3 android_app/tool/test_ui_scan.py && python3 android_app/tool/ui_scan.py   # ratcheted UI rules (replaces flutter_ui_audit.py, which is gone)
```

- Phase 0 is done when all three CI workflows are green on the same commit and a deliberately broken test stops the APK from publishing.
- Each Phase 1 EA item is done only after your MetaEditor compile and a demo run of the affected flow.
- Each Phase 2 item is done when its tests pass in CI, the UI audit shows no new critical finding, and you have tried the published APK on your phone against a demo account.


## Progress log

- 2026-11-13: Phase 1A app and EA reject done (app 2.58.0, EA 4.42, needs MetaEditor compile + demo). Phase 0 done except APK gate (dropped by owner's design) and bridge/app CI is green. Bridge 1.32.1: failed critical alerts retried (Phase 1 bridge item 6). Bridge 1.33.0: WebSocket `maxPayload` 1 MiB, nonce pattern, strict hex signature check, `.env.example` drift fixed with a test (Phase 3 items 2, 3, 6).
- 2026-11-13: Bridge 1.33.1 (Z-VWAP loss guard keyed by account + deployId) and 1.34.0 (daily-loss tracker seeded from the journal, so a restart keeps the day's loss). App 2.58.2 (news links http/https only, Android backup off). App 2.59.0: Phase 2 item 1 shipped as a first version, a Trade history screen under Analytics (closed trades, win rate, averages, P&L by symbol and day, symbol and range filters, CSV copy). Not yet: charts, strategy filter, file export.
- 2026-11-13: Bridge 1.35.0: `npm run doctor` (Phase 2 item 16): checks secrets, TLS certificate and expiry, key, data folder and ports, and prints a fix per failure.
- 2026-11-13: EA 4.43: atomic state-file writes (write .tmp then FileMove with FILE_REWRITE, fallback to in-place) (Phase 1 EA item 1). NOT compiled or run: needs MetaEditor compile and a demo restart check.
- 2026-11-13: EA 4.44: unrecognised message types are logged instead of dropped silently (Phase 1 EA item 10, log only; no error ACK, which would need a wire change). Not compiled.
- 2026-11-13: App 2.60.0: Settings shows the app version (Phase 2 item 9, About part, app version only; bridge and EA versions need the version handshake in Phase 4).
- 2026-11-13: Bridge 1.36.0 + app 2.61.0: one-paste pairing (Phase 2 item 2, first half). `npm run issue-token -- --sub <id> --url wss://host:8443` prints a connection string; the Setup screen fills its three fields from it. Not done: QR scan (needs a vetted scanner package) and the Check connection button.
- 2026-11-13: App 2.62.0: Help & glossary screen under Settings (Phase 2 item 3, first version): 16 searchable entries in core/help/help_catalog.dart, with a test that bans secret-storage wording and profit promises. Not yet: moving the existing info-icon texts into the catalog, and feeding it to the assistant (item 8).
- 2026-11-13 app 2.63.0: "Check connection" button on the Setup screen (address, server, certificate, token, signature, phone clock). The "MT5 terminal connected" step is not included: the EA sends ACCOUNT_INFO only once on connect, so there is nothing reliable to probe.
- 2026-11-13 app 2.64.0: info icons can link to the Help glossary ("More in Help"; helpId on FeatureInfoIcon, wired for Rescue Hedge, Grid Cycle, Re-anchor). The other ~37 icon texts stay local because each is specific to its setting; moving them all would lose that context.
- 2026-11-13 app 2.65.0: Settings "Changed" marker on every feature switch that differs from its default, and "Reset <section>" in each card while something is changed (Phase 2 item 4, flags only; the EA tuning values keep their own per-field controls).
- 2026-11-13 app 2.66.0: tablet/landscape first step (Phase 2 item 12): tab content is capped at 840 px and centred on wide screens (WideScreenBounds). Side-by-side positions + ticket is not built: it needs the PageView shell reworked and a device to judge.
- 2026-11-13 app 2.67.0: demo mode (Phase 2 item 11): "Try the demo" on first-run Setup feeds sample account and gold ticks through a DemoWebSocketService that refuses every send; an always-visible DEMO banner with Exit; not persisted. Positions, orders and history are not simulated yet.
- 2026-11-13 app 2.68.0: QR scan on the Setup screen (mobile_scanner 7.4.2, exact pin; verified publisher, about 2.3M downloads a month). The bridge does not print a QR yet: until it does, make a QR of the mtx1: line with any QR tool. pubspec.lock is regenerated by CI pub get; commit it once a local Flutter run updates it.
- 2026-11-13 bridge 1.37.0: `npm run issue-token -- --sub <id> --url wss://host:8443 --qr` also prints the pairing string as a terminal QR that the app (2.68+) scans. New dependency qrcode-terminal 0.12.0 (exact pin, no runtime dependencies) plus @types/qrcode-terminal for types.
- 2026-11-13 app 2.69.0: empty Dashboard shows a two-step checklist (bridge reached / terminal reported) driven by the connection status, in place of one line. The "risk limits reviewed" and "first order" steps from the plan are not built: the app has no reliable signal for them.
- 2026-11-13 app 2.70.0: What's new screen under Settings (Phase 2 item 9, list only: no automatic popup, so it cannot interrupt trading; a test keeps the newest entry in step with kAppVersion). The off-by-default feature switches are not offered from it.
- 2026-11-16 new plan `docs/DISCIPLINE_AND_INSIGHT_PLAN.md` (seven steps: trading-plan rules enforced on the bridge, then performance and review screens). Bridge 1.38.0 is its step 1: `persistence/equityJournal.ts` records one balance/equity sample per account per 5 minutes from the ACCOUNT_INFO stream (monthly files, async writes), and `GET_EQUITY_HISTORY` answers with chart points, day rows and a drawdown summary. Not yet used by the app. Deposits and withdrawals are not told apart from gains and losses (`flowsKnown: false`). Also fixed `check_wiring.py <TYPE> --kind request`, which wrongly demanded an EA dispatch branch for a bridge-answered request.
- 2026-11-16 bridge 1.39.0: trading plan (step 2 of `docs/DISCIPLINE_AND_INSIGHT_PLAN.md`). `SET_TRADING_PLAN` stores per-account rules on the bridge (daily and weekly loss limit on equity, entries per day, pause after losing orders, trading hours, risk per order, lock in a good day); `evaluatePreTradeGuards` refuses new entries with a `PLAN_*` code and never refuses an exit; a commitment switch defers any loosening to the next day boundary; `TRADING_PLAN_STATE` is pushed on change and replayed on connect. The app cannot set a plan yet (step 3).
- 2026-11-16 app 2.71.0: Trading plan screen under Settings, a room-left strip on the order ticket and Dashboard, and a disabled Send button with the reason while the plan refuses entries (step 3 of `docs/DISCIPLINE_AND_INSIGHT_PLAN.md`). Needs bridge 1.39+. `pubspec.lock` regenerated by a local `flutter pub get` (adds mobile_scanner).
- 2026-12-13 app 2.76.0: UI review Tranche 1 (`docs/UI_REVIEW_2026-12.md`). Lot sizing on the chart builder and floating bar uses tick size (was about 10x too large on 3/5-digit symbols); Scale In risk and stop-side check; App Lock covers every route, dialog and sheet; PANIC and Emergency copy follow the Basket Command Scope; Hedge All shows the live abort limit; positions say "not reported yet" instead of "nothing open"; onPositive/onNegative tokens; Close button beside swipe; decimal comma on 28 more fields plus the shared Night Scalp / Swing number field; Grid form validates collapsed sections. New tooling: `scripts/check_wiring.py`, `android_app/tool/ui_scan.py` (ratchet), `test/all_looks_sweep_test.dart`, project skills in `.claude/skills/`. No bridge or EA change.
