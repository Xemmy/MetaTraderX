# Next steps

Follow-ups after the dedup pass (bridge 1.18.1, EA 4.26, app 2.27.1+77).

## 1. Verify the EA changes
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

## 4. Unused code
- Not done: deleting was blocked by the permission classifier, so it needs your go-ahead.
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
- [ ] 63 Flutter tests fail on the baseline too (`activity_tab`, `grid_pending_edit`, `grid_zone_status`, `let_it_run_control`, `pair_averages_section`, `positions_search_filter`, `settings_tab`, `widget_test`): the framework's "ListTile inside a DecoratedBox with a background color" assertion. Not caused by the dedup pass or this change.
- [ ] `dart format` flags ~350 of 394 files on the baseline (CI step is informational). New code was not reformatted repo-wide.
- [x] No doc besides `mt5_ea/README.md` lists the EA headers; it already includes `Common.mqh`.
