# Next steps

> The current roadmap is `docs/IMPROVEMENT_PLAN.md` (2026-11-13). This file is the October audit it draws on.

Follow-ups after the dedup pass (bridge 1.18.1, EA 4.26, app 2.27.1+77).

## 1. Verify the EA changes
Needs you: these need MetaTrader 5 / MetaEditor (Windows), which a cloud session doesn't have.
- [ ] Compile `mt5_ea/BridgeEA.mq5` in MetaEditor. No MQL5 compiler was available; only the deskcheck scripts ran.
- [x] Check for name clashes with the new `Common.mqh` helpers (grep: each is defined once, only in `Common.mqh`): `ClampD`, `ClampI`, `DayStart`, `TruncateComment`, `ReadWholeFile`, `WriteStateFile`, `PruneClosedTicketVars`, `MoneyPerPriceUnitLoss`.
- [ ] Demo/tester run: grid deploy and state persist/restore, Manual Risk/TP guards, Control Panel status label, close-all and per-symbol breakeven close.

## 2. Known failing test (not caused by the dedup pass)
- [x] `android_app/test/structure_map_screen_test.dart`: "falls back to the bridge-cached snapshot" was a test bug (no symbol selected, so the symbol guard hid the snapshot). Test now picks the symbol first; passes.

## 3. Inconsistencies (resolved in bridge 1.18.1 / EA 4.27 / app 2.27.2+78)
- [x] Comma decimals: EA Tuning dialogs now accept "2,5" like the other settings dialogs.
- [x] Manual TP pips: dashboard `_trailPips` uses `trimDecimals(…, 2)` (20.25), matching Settings.
- [x] Signed P/L: zero is unsigned everywhere (`PnlText`, activity stats, banner, main screen, command bar), matching `formatSignedMoney`.
- [x] Price decimals: one `guessPriceDigits` cut-off (>= 50) in `price_format.dart`, used by all seven sites.
- [x] `standing_strategy_form_parts._trim` uses `trimDecimals(v, 6)`.
- [x] Risk caps: EA X-Grid and Z-VWAP now reject `totalRiskPercent` > 20, matching their bridge schemas (they accepted up to 100). Night Scalp / Swing stay at 5.
- [x] EA timestamps: all epoch-ms `StringFormat` args (`timestamp`, `t*Ms`, `latencyMs`, trade-update `ticket`) use `%I64d`. Still worth a MetaEditor run to confirm the output.
- [x] Inline close-position confirms use `confirmDestructiveAction` (`position_group_card.dart`, `unmanaged_position_card.dart`, `recent_activity_panel.dart`).

## 4. Unused code (reviewed; kept on purpose)
- [x] `vps_bridge/src/signals/signalTextParser.ts` and `signalKeywords.ts` (~900 lines): **keep**. They are step 1 of 8 in `docs/TELEGRAM_SIGNALS_PLAN.md` and are unwired by design until the signal engine (steps 2-8) exists. Wiring them up is that feature, which needs real channel messages first (see the plan's "Next input needed"). `isRecognizedInstrumentId` stays exported for the parser.
- [x] Test-only methods: **keep**. `TcpBridgeServer.isConnected` is the sync point for ~30 waits in `tcpBridge.mockMt5.test.ts`. `SymbolCatalog.isAvailable` is a 3-line read-only query with its own test. Neither is dead weight.
- ~90 payload interfaces in `vps_bridge/src/schemas/types.ts` have no importers. They document wire frames; treat as docs, not dead code.

## 5. Duplicates intentionally skipped (revisit only with a design decision)

**EA**
- ProfitCycle/Rescue slot registries and guard checks.
- Market-entry and market-close `MqlTradeRequest` blocks (deviation, `type_time`, `tp`, error logs differ).
- Pending-remove blocks (MaxLotLadder removes only PLACED/PARTIAL orders).
- Night Scalp / Swing deal handlers and deploy plumbing.
- ManualRisk vs ManualTp group code (rounding is opposite on purpose).
- ATR/MA/RSI handle caches, VWAP sum kernel, array-removal families.
- `ReversalGuard` P+S+C (uses cached commission).

**Bridge**
- Guard-result handling in `wsServer.ts`: ~12 near-identical reject blocks with different correlation ids.
- Connect-time replay loops (9; `MARKET_WATCH_SYMBOLS` needs a mapping step).
- `symbolsMatch` / `formatAge` (copied on purpose, per code comment).
- Remaining schema fragments: id string, symbol, BUY/SELL, and the 11 empty-payload schemas (`emptyPayloadSchema($id)`); generate `setEaConfig`'s `anyOf` list.
- Symbol-meta type overlap in `types.ts`, `gridRiskGuard.ts`, `maxLotLadderGuard.ts`, `symbolExposure.ts`.
- `MISSED_HEARTBEAT_LIMIT` stays separate (app-side vs EA-side timeouts).

**App**
- Number-edit dialog copies (comma parsing differs).
- EA Tuning switch/value rows (4 classes); `_ScopeChip` vs `StatusPill`.
- ManualRisk/ManualTp `_GroupRow` and group preview.
- `_StatusNote` vs hand-written "not connected" rows; EA notes list (prefix handling differs).
- "Whole number or fixed decimals" formatter family.
- Weighted-average loops in `manual_risk_sl_calculator` and `manual_tp_calculator`.
- Time formatting: `localHhmm`, `relativeTimeLabel`, `_agoLabel`.
- Scale-in flow duplicated in `positions_tab.dart` and `position_group_card.dart`; ModifySlTp sheet openers.
- `InfoChip` / `_Chip`, `PnlBadge` / `_PnlPill`.
- Single-position `floatingPnl + swap + commission` (8 sites).
- Model JSON closures in `ea_config.dart`, `profit_cycle.dart`, `rescue_status.dart` (one-liners; not worth a helper).

## 6. Housekeeping
- [x] 63 Flutter tests failed on the framework's "ListTile inside a DecoratedBox with a background color" assertion. Fixed in app 2.27.3+79: `CollapsibleSectionCard` and the positions `_ColorAccentExpansionPanel` now paint their fill and border with a `Material` instead of a coloured `Container`, which also makes the header's ink splash visible. Full suite on Flutter 3.47.7: 1679 pass, 0 fail.
- [x] `dart format` flags ~350 of 394 files: **left as is on purpose**. `flutter-ci.yml` records the decision (an informational step, and no repo-wide reformat because of the churn). Format new or changed files locally.
- [x] No doc besides `mt5_ea/README.md` lists the EA headers; it already includes `Common.mqh`.

---
Audit pass (2026-10-18, bridge 1.18.1 / EA 4.27 / app 2.27.3+79). Severity in brackets. Line numbers as of 5e0af8b.

## 7. EA: trade-safety fixes
Needs you: compile + demo run after each.
- [x] [high] Kill-switch retry re-hedges frozen hosts and hedges its own hedges: `HedgeOrCloseAllOwnedPositions` (BridgeEA.mq5:1727) skips only Rescue; `SweepResidualHaltExposure` (:1849) calls it every 5 s while residue remains. Skip `IsKillSwitchHedgeMagic`/`IsKillSwitchFrozenHost` there; comment at :711 claims this already happens. Both `configs/*.set` enable PreferHedge. Also `g_killSwitchFrozenHosts` is cleared in OnInit (:1115) – rebuild from hedge magics. **Fixed (EA 4.28): retry now skips frozen hosts and kill-switch hedges. Still open: rebuild `g_killSwitchFrozenHosts` after a restart. Needs MetaEditor compile + demo run.**
- [x] [high] EXECUTE_ORDER groups/tranches/`g_groupSeq` not persisted (:499, BasketManager.mqh:1796): after restart old tranches lose CLOSED/FIBL/Chandelier and new group 1 reuses magic base+10..12. **Fixed (EA 4.29): `MTX_GroupState_<login>_<magic>.json`, restored in OnInit, validated against live position magic. Deskcheck clean; needs MetaEditor compile + demo restart test (open A/B/C order, remove/reattach EA, check CLOSED update + FIBL + new group id).**
- [ ] [med] Grid id space exhausts after ~100 lifetime deploys (StrategyXGrid.mqh:766) and lands in the Martingale band; add a deploy-time check / wrap.
- [ ] [med] Z-VWAP lifecycle: no STOP_STRATEGY_DEPLOY, no removal/cap, duplicate deployIds accepted, not persisted, `g_zVwapSeq` resets, ATR handle (:164) never released, trailing armed before validation (:112).
- [ ] [med] Auto-Strategy off also disables Z (and likely N/S) time exits on open positions (BridgeEA.mq5:1387; StrategyZ_VWAP.mqh:217).
- [ ] [med] EXECUTE_ORDER doesn't check SL/TP side or stops level unless `reanchorStops` (:3200-3296).
- [ ] [med] FIBL marked applied even when the modify fails (:3426); `BrokerModifySlTpAsync` (:3808) should normalize prices and check stops/freeze level once for all callers.
- [ ] [med] REVERSE_ALL: SL at breakeven → zero distance → reversal rejected after closing; no `ApplyLotCap`; reverses grid/ProfitCycle legs (BasketManager.mqh:1758).
- [ ] [med] `CalculateLotSize` (:4090) and grid budget (StrategyXGrid.mqh:875/922) use `SYMBOL_TRADE_TICK_VALUE`; switch to `MoneyPerPriceUnitLoss` (Common.mqh:55).
- [ ] [med] Restart loses Rescue slots, Profit Cycles, grid `trailingStop` opt-in; `g_trailingDeployIds` never trimmed.
- [ ] [med] `WriteStateFile` (Common.mqh:78) truncates in place every 5 s; write `.tmp` + `FileMove(FILE_REWRITE)`.
- [ ] [med] `JsonExtractNumber` (:5855) treats null/true/"abc" as present 0; extractors match the first key anywhere in the text (`type`, `timestamp` too); whitespace skip ignores newlines.
- [ ] [low] Socket: partial `SocketSend` breaks framing (:2445); `g_rxBuffer` unbounded; UTF-8 split across reads; reconnect blocks OnTimer up to `InpSocketTimeoutMs`.
- [ ] [low] Unknown message types dropped silently (:2861) – log + error ACK.
- [ ] [low] ProfitCycle handles stuck at INVALID_HANDLE, M5/14 hardcoded; PC and Z handles not released in OnDeinit.
- [ ] [low] `EpochMillis()` is second resolution (:5579); use `GetTickCount64` offset.
- [ ] [low] `ReversalCandleAgainst` calls `CopyRates` every tick before the new-bar check (ReversalGuard.mqh:398).
- [ ] [low] 64-bit tickets logged with `%d` (5 in BridgeEA, 18 in BasketManager); `NormalizeVolume` returns 0 when VOLUME_MAX is 0 (:4134).
- [ ] [low] `LogDebugOn`/`LogInfoOn` unused (Logging.mqh:50) – hot paths format strings that get dropped.

## 8. Bridge: safety and config
- [x] [high] Numeric env vars parsed with `Number(env ?? default)` and never validated (config.ts:95, 136-176): NaN disables the HMAC skew check, nonce cache and every risk guard; `""` → 0 disables caps. Reject non-finite at startup. **Fixed (bridge 1.18.2): `envNumber` falls back on blank, throws on non-finite; test added.**
- [x] [high] `setup-windows.ps1` (:97-115) generates the HMAC secret but leaves the JWT secret as the `.env.example` placeholder with `NODE_ENV=development`. Generate both; refuse placeholder secrets. **Fixed (bridge 1.18.2): script generates JWT_SECRET; config warns/throws (prod) on placeholder secrets. Not run on Windows.**
- [x] [high] Trade-Copier `broadcast: true` skips every pre-trade guard (wsServer.ts:1220, 1361-1393). Run guards per connected account. **Fixed (bridge 1.18.3): guards extracted to `evaluatePreTradeGuards`; a broadcast runs them per terminal against that terminal's own telemetry, delivers only to passing accounts (`MessageMeta.deliveryTargets`/`payloadByAccount`), and sends a per-account ERROR for each skipped leg. `test/tradeCopierGuards.test.ts`. Known remaining: `ZVwapConsecutiveLossGuard.registerDeploy` is keyed by deployId only, so a shared deployId across copier legs attributes to the last account.**
- [x] [high] **Accepted by the owner (2026-11-13), no change planned:** `TERMINAL_STORE_PASSWORDS_INSECURE=true` keeps added accounts' MT5 passwords in PLAINTEXT in `vps_bridge/data/terminals.json` (terminals/terminalProvisioner.ts, config.ts, `.env.example`; grep `TODO(security)`). The file sits on the same VPS that runs the terminals, so this is accepted as is. Revisit only if the registry is ever stored or backed up off that machine.
- [ ] [med] EA TCP INIT is unauthenticated (tcpBridge.ts:310-360): any local process can claim an account_id, kick the real EA, inject SAFETY_LOCKOUT_CLEARED/TRADE_UPDATE. Add a shared-secret handshake.
- [ ] [med] `accountInfoSchema`/`tradeUpdateSchema` validate app-sent frames (validator.ts:65) that are then ACKed and dropped; EA-sent frames that feed the guards are never validated.
- [ ] [med] REVERSE_ALL, ACTIVATE_DORMANT_GRID, ENABLE_AUTO_STRATEGY, RESCUE_HEDGE bypass drawdown/daily-loss guards (wsServer.ts:1353).
- [ ] [med] Daily-loss tracker is memory-only (gridRiskGuard.ts:365); seed from the trade journal at startup.
- [ ] [med] Trade journal does sync append/full-file read on the order path, no rotation, no rate limit on GET_TRADE_HISTORY, write errors swallowed (tradeJournal.ts:61-98).
- [x] [med] `BRIDGE_CONTROL_FILE=` (empty, .env.example:160) defeats `??` in supervisor.ts:145 – STOP/START/RESTART dead. Same `??`-vs-"" issue for `LOG_FILE` etc. **Fixed (bridge 1.30.0): `utils/envString.ts` reads a blank string/path setting as unset in config.ts and supervisor.ts (control/status files, TLS paths, TCP_HOST, TCP_ALLOWED_IPS, LOG_LEVEL, terminal/alert/journal paths). `LOG_FILE=` keeps meaning "no log file"; JWT issuer/audience left as they are (existing tokens). Tests: envString.test.ts, configEnvNumber.test.ts.**
- [ ] [med] No `maxPayload` (ws default 100 MiB) and no `bufferedAmount` backpressure on sends (wsServer.ts:467, 905).
- [ ] [med] `.env.example` drift: `HMAC_MAX_SKEW_MS=15000` vs code 3000; missing `MAX_DAILY_LOSS_MONEY`, `MIN_FREE_MARGIN_RATIO_PERCENT`, `MAX_ZVWAP_CONSECUTIVE_LOSSES`.
- [ ] [med] Add a test that every `MESSAGE_TYPES` entry is forwarded or locally handled (relay.ts:96) – unknown ones currently ACK green.
- [ ] [low] HMAC canonical string `nonce.accountId.broadcast` is ambiguous with dots in nonce (hmac.ts:79) – add a nonce `pattern`; odd-length hex sig accepted (:104).
- [ ] [low] Five different "which account" rules (wsServer.ts:537, 1270, 1718, 1756, 1871; relay.ts:220) – one helper.
- [ ] [low] Add an `EaBroadcastType` union to drop ~10 `(type as string)` casts (wsServer.ts:646-822).
- [ ] [low] Misplaced doc comment (wsServer.ts:922); Q_ASSISTANT logs `{ error }` not `{ err }` (:1801); critical-event notifier sets dedupe before send, so failures never retry (criticalEventNotifier.ts:59); supervisor poll promise unhandled (supervisor.ts:153).
- [ ] [low] TCP INIT accepts empty/unbounded `account_id`; `socket.write` ignores backpressure. **Partly fixed (bridge 1.30.0): an empty or login-0 `account_id` (an EA that connected before its terminal logged in) is no longer registered, so it can't show up as a phantom account "0" or page "terminal disconnected"; the length bound and backpressure are still open.**
- [ ] [low] `tsconfig` excludes `test/` and `scripts/` from type checking; `noUncheckedIndexedAccess` off. `LADDER_DRAWDOWN_OVERRIDE` unused export. `@sentry/node` v7.

## 9. App: safety and robustness
- [x] [high] Release keystore removed from the repo (app 2.27.5+81); release builds use debug signing, so CI APKs no longer update in place. The old key is still in git history; treat it as burned.
- [x] [high] `websocket_service.dart` callbacks (onDone/onError/ready, :524-537) don't check the channel is still current; a stale attempt after `reconnectAfterResume` can mark the new socket connected or tear it down. **Fixed (app 2.27.4+80): callbacks check the channel is current. Also covers the double-disconnect and late-after-dispose items. New `websocket_service_reconnect_test.dart`; Flutter isn't installed here, so not run.**
- [ ] [med] A failed connect runs `_handleDisconnect` twice (ready + stream error) → double backoff, double events; add jitter.
- [ ] [med] Late `ready.catchError` after `dispose()` adds to closed controllers (StateError → Sentry).
- [ ] [med] "Allow insecure certificates" switch available in release (setup_screen.dart:144); gate on `kDebugMode` or show a persistent warning.
- [ ] [med] App Lock: single SHA-256 PIN hash, no attempt limit (pin_hasher.dart:158, lock_screen.dart:51); fails open on storage error/timeout (app_lock_providers.dart:67).
- [ ] [med] Clock skew > 3 s rejects every command with a generic "Message was rejected"; estimate offset from ACK timestamps and label the expired-timestamp case (wire_labels.dart:79).
- [ ] [med] `reconnectAfterResume` runs on every `resumed`, including after biometric/system dialogs (main_screen.dart:76); track a real `paused`.
- [ ] [med] LockScreen replaces MainScreen (app.dart:79), losing tab/form state; overlay it in a Stack.
- [ ] [med] "Waiting for EA write" timer/state repeated ~9× across settings sections (ea_tuning_section.dart:411/1081/1670/2275, manual_risk/tp, reversal, breakeven_trail, virtual_sl_tp); extract next to `ea_write_status.dart`.
- [ ] [med] No tests for real `WebSocketService` reconnect, AppLock, lock screen, command_bar_screen, strategy_x_grid_form, position_group_card, modify_grid_sheet, copy_trade_ui.
- [ ] [low] Dead code with tests only: `price_points_calculator.dart`, `recommendation_card.dart`, `tranche_splitter.dart`; `DashboardNotifier.closeRunner` (:289) uncalled.
- [ ] [low] `cupertino_icons` unused; `assets/icon/` bundled but unread; stale url_launcher comment in pubspec.yaml:70.
- [ ] [low] Lints: add `unawaited_futures`, `discarded_futures`, `cancel_subscriptions`, `close_sinks`, `avoid_dynamic_calls`, strict-casts/raw-types.
- [ ] [low] Deps probably a major behind (unverified): flutter_lints 5, flutter_riverpod 2, flutter_local_notifications 18, local_auth 2.
- [ ] [low] Hardening: TradingView WebView interpolates `symbol` into JS unescaped (tradingview_chart_screen.dart:36); news links open any scheme (news_rows.dart:109); `allowBackup` defaults on; no FLAG_SECURE.
- [ ] [low] Preset delete has no confirm (command_bar_screen.dart:280).
- [ ] [low] `GET_TRADE_HISTORY`/`TRADE_HISTORY` implemented in bridge but unused by the app – wire it or drop it. Deprecated `hedgeSlUsd` alias (rescueHedge.schema.ts:87, RescueHedge.mqh:3151) can go.

## 10. Large-file splits (along existing seams)
- [ ] `wsServer.ts` (2046) → `telemetryCache.ts` (maps + EA-frame ingest, :266-843), `gridLegs.ts` (:937-1091), `guardPipeline.ts` (:1348-1629, unit-testable), `readHandlers.ts` (:1683-1992 + type→handler map), `accountScope.ts`; core ≈ 400 lines.
- [ ] `BridgeEA.mq5` (5968) → KillSwitch, BridgeTransport (:2287-2860), Json (:5584-), Tranches, TradeOps, Chandelier, ExecTrace, Telemetry, GlobalBETrail .mqh. `HandleIncomingMessage` (:2465-2860) → table of payload-carrying types.
- [ ] `RescueHedge.mqh` → move EA-wide config (`SendEaConfig`/`HandleSetEaConfig`, :2051-3056) to `EaConfig.mqh`.
- [ ] `StrategyXGrid.mqh` → GridPersistence, GridModify, GridStagger, GridBreakeven, GridDormant, GridProfitCycle.
- [ ] `dashboard_notifier.dart` → message handlers (:1599-2085), CopyTradeCoordinator (:1254-1350), deploy/stop commands, watch-list.
- [ ] `ea_tuning_section.dart` → one file per section (KillSwitch, GridBreakeven, BasketScope); `pair_averages_section.dart` → `symbol_breakeven_controls.dart`; `command_bar_screen.dart` → `_PipsAndPriceField` + sizing widgets into `execution/widgets/`.

## 11. Tooling, CI, repo hygiene
- [ ] `.claude/skills/wire-command/scripts/check_wiring.py --all` is broken: it can't parse `MessageType = (typeof MESSAGE_TYPES)[number]` (types.ts:59) and flags all 41 commands. Fix it and run it in CI.
- [ ] CI: README says APKs build on every `android_app/**` push but `android-apk.yml` only triggers on this branch; `flutter-ci.yml` PR-only with the old combined cache step; no `concurrency` cancel; CI Flutter 3.35.5 vs local 3.47.7.
- [ ] Delete `mt5_ea/report.txt` (stale generated log list) and gitignore it.
- [ ] Move completed plans to `docs/archive/`: ANALYTICS_PROGRESSIVE_DISCLOSURE, DRAWDOWN_AND_LOTCAP, MQL5_DESKCHECK, NEWS_FEED (+ PROFIT_CYCLE_ZONE_RESCUE_USABILITY after a check). Refresh USABILITY_ROADMAP status board (884 tests → 1679).
- [ ] `mt5_ea/README.md` stops at "Since 4.23"; add a short changelog. Root README setup step 6: mention the optional JWT token field.
- [ ] `deploy-all.ps1` restarts the bridge (:121) before copying the EA (:124); running terminals keep the old EA until reloaded – note the reload step or reorder.
