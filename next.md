# Next steps

Follow-ups after the dedup pass (bridge 1.18.1, EA 4.26, app 2.27.1+77).

## 1. Verify the EA changes
- [ ] Compile `mt5_ea/BridgeEA.mq5` in MetaEditor. No MQL5 compiler was available; only the deskcheck scripts ran.
- [x] Check for name clashes with the new `Common.mqh` helpers (grep: each is defined once, only in `Common.mqh`): `ClampD`, `ClampI`, `DayStart`, `TruncateComment`, `ReadWholeFile`, `WriteStateFile`, `PruneClosedTicketVars`, `MoneyPerPriceUnitLoss`.
- [ ] Demo/tester run: grid deploy and state persist/restore, Manual Risk/TP guards, Control Panel status label, close-all and per-symbol breakeven close.

## 2. Known failing test (not caused by the dedup pass)
- [x] `android_app/test/structure_map_screen_test.dart`: "falls back to the bridge-cached snapshot" was a test bug (no symbol selected, so the symbol guard hid the snapshot). Test now picks the symbol first; passes.

## 3. Inconsistencies found, deliberately not changed (need a decision)
- [ ] Comma decimals ("2,5"): rejected in EA Tuning dialogs, accepted in the other settings dialogs.
- [ ] Manual TP pips: dashboard `_trailPips` shows 20.3, Settings `_trimNumber` shows 20.25.
- [ ] Signed P/L: `> 0` sites show `0.00`, `PnlText` and `>= 0` sites show `+0.00`.
- [ ] Price decimals guessed with different cut-offs (>=50, >=20, >=100) in position cards, structure map, safety banner.
- [ ] `standing_strategy_form_parts._trim` prints full float precision.
- [ ] Z-VWAP `totalRiskPercent` cap is 100; Night Scalp and Swing cap at 5.
- [ ] EA timestamps: `"timestamp":%d` with 64-bit `EpochMillis()` almost everywhere vs `%I64d` in `StrategyS_Swing.mqh:643`. Check in MetaEditor whether `%d` truncates, then standardize.
- [ ] Inline close-position confirms skip `confirmDestructiveAction` (`position_group_card.dart`, `unmanaged_position_card.dart`, `recent_activity_panel.dart`). Switching changes the title `?`, default button label and makes the confirm button red.

## 4. Unused code
- [ ] `vps_bridge/src/signals/signalTextParser.ts` and `signalKeywords.ts` (~900 lines) are imported only by their own test. Wire up or delete (`isRecognizedInstrumentId` in `symbolMapper.ts` is exported only for it).
- [ ] Test-only methods: `SymbolCatalog.isAvailable`, `TcpBridgeServer.isConnected`.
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
- [ ] `dart format` flags ~350 of 394 files on the baseline (CI step is informational). New code was not reformatted repo-wide.
- [x] No doc besides `mt5_ea/README.md` lists the EA headers; it already includes `Common.mqh`.
