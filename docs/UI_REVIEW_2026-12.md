# MetaTraderX UI and automation review, December 2026

Date: 2026-12-13

## Scope

This review covered the Flutter app (`android_app/`), its design system (`docs/DESIGN_SYSTEM.md` and the token code), the UI tests and CI, the build and deploy scripts, the MT5 on-chart panel, and the Claude tooling (skills, `CLAUDE.md`). It was done by reading source. Nothing was run on a device.

It had two parts:

- **In-app automation UX** (IDs `AUV-n`, `AUG-n`): 2 reviewers and 2 adversarial verifiers. 36 findings, 0 refuted. The verifiers also raised 11 further items. They are listed at the end of that section and are not part of the 36.
- **Design, UI code, tests, skills and repo automation** (IDs `DOC`, `TOK`, `A11Y`, `CMP`, `UXC`, `UXT`, `UXP`, `TST`, `SKL`, `AUT`, `RDM`): 11 reviewers, each checked by an adversarial verifier, plus a completeness critic. 174 findings, 0 refuted.

That makes 210 verified findings in total. Where a verifier corrected a finding, this document uses the corrected version and the corrected severity.

The review digest gives file:line evidence for the automation findings and for 25 of the 174 design and code findings. For the other findings the digest has only the title. Their Evidence cell says "Not in digest".

Status values:

- "Fixed (Tranche 1)": changed in this session.
- "Partly fixed (Tranche 1)": partly changed. The cell says what remains.
- "Open: backlog n": not changed. The number is the plan's backlog item:
  1. EA and wire truthfulness
  2. Automation centre
  3. Order intent
  4. Component kit
  5. Visual regression
  6. Accessibility contract
  7. Generate, don't mirror
  8. Release hygiene

Backlog 7 is also used for documentation drift. The plan holds back the full `DESIGN_SYSTEM.md` rewrite until the owner decides whether the classic look survives.

## What is already good

- Colour comes from one source, and the raw-colour lint holds with 0 violations.
- P&L colouring, the haptics vocabulary, LiveFlash, ConnectionBanner, view memory, storage keys and tab indices match the design doc. In each case a test pins them.
- All 18 hexes of the doc's colour table and the JSX TOKENS match `AppColors`.
- The classic risk card shows unknown as unknown, not as zero.
- The Manual order ticket has a real send/await state machine, side-aware SL/TP errors, stale-price and plan-lock gating and a drawdown cap.
- EA settings writes are never optimistic.
- Where the EA reports back, the UI is honest and well built. This covers SET_EA_CONFIG guards, Zones and per-symbol "Close at profit".
- The wire surface is almost fully used. The app sends 62 of 65 message types, and every inbound type has a handler.
- Peripheral screens state limits at the point of action. The most dangerous switches need a typed word.
- The repo already turns conventions into failing checks:
  - source-scan colour and currency tests
  - a token-parity test against the React reference
  - version and What's-new sync tests
  - a self-tested EA desk-check (20 EA files, 32 self-tests, clean)
- Labelling has a reasonable baseline:
  - 60 of 66 IconButtons have tooltips.
  - 90 of 100 text fields have labels.
  - A reusable reduce-motion helper exists.

## 1. In-app automation UX

| ID | Severity | Finding | Evidence | Status |
|---|---|---|---|---|
| AUV-1 | Critical | The Auto-Strategy switch can read Off while the EA trades, or Armed after an EA restart reset it, because no handshake sends AUTO_STRATEGY_STATUS and the bridge drops its replay copy on disconnect. | mt5_ea/BridgeEA.mq5:3518; vps_bridge/src/ws/wsServer.ts:867 | Open: backlog 1 |
| AUV-2 | Critical | The app-bar PANIC dialog said hand-opened trades are "not touched" (and, with no basket, "every position this EA owns") while NUKE_ALL follows the Basket Command Scope. | android_app/lib/features/main/screens/main_screen.dart:181-223, 187-188 | Fixed (Tranche 1) |
| AUV-3 | Critical | Basket Target, Basket Equity Trail and Time Exit show what this phone last requested, never what the EA holds, so they read Armed after firing and Off after an app restart. | android_app/lib/features/dashboard/state/dashboard_notifier.dart:656-687, 931-943; vps_bridge/src/schemas/types.ts:784 | Open: backlog 1 |
| AUV-4 | Critical | After an app restart one grid switch (Let it run or Trailing stop) silently overwrites the other, because SET_GRID_RUN_MODE carries both flags and the sibling value comes from a session-local set. | positions_tab.dart:905-915; StrategyXGrid.mqh:2850, 2858-2861 | Open: backlog 1 |
| AUV-5 | Critical | Night Scalp and Swing read "Watching" and promise unattended trading and a session-end close while the Auto-Strategy gate has them frozen. | mt5_ea/BridgeEA.mq5:1535-1552; mt5_ea/StrategyS_Swing.mqh:764, 821 | Partly fixed (Tranche 1): deploy copy now mentions the gate; status still reads "Watching" while gated, backlog 1 and 2 |
| AUV-6 | Critical | VWAP Fade watchers are armed invisibly, cannot be stopped, stack on repeat deploys, and the app drops the EA's ARMED confirmation. | StrategyZ_VWAP.mqh:172-173; vps_bridge/src/schemas/types.ts:1546 | Partly fixed (Tranche 1): form copy now true about stopping and the loss limit; watchers still invisible and unstoppable, backlog 1 |
| AUV-7 | High | Copy for Time Exit, Basket Target, Equity Trail, Cancel Pendings and Scale Out said "every position this EA owns" while the EA applies the Basket Command Scope. | BasketManager.mqh:839, 227-230; emergency_actions_panel.dart:121, 343 | Fixed (Tranche 1) |
| AUV-8 | High | Seven of ten arming switches act on one tap with no confirmation or preview, including rules that close positions at once. | dashboard_tab.dart:963, 991, 1032; emergency_actions_panel.dart:391-429, 471 | Open: backlog 2 |
| AUV-9 | High | No screen answers "what is armed right now", and the only master-gate control sits in a Dashboard block the trader can hide. | positions_tab.dart:437-438; dashboard_tab.dart:167-173 | Open: backlog 2 |
| AUV-10 | High | There is no master pause: Auto-Strategy gates only four entry engines, and PANIC closes positions but leaves every automation armed. | BridgeEA.mq5:1535-1552, 1640-1643, 1682-1684 | Open: backlog 2 |
| AUV-11 | High | Recent Activity shows no symbol or cause, so automation closes look like manual ones; the persistent Trade History journal exists but carries no cause (verifier correction). | recent_activity_panel.dart; activity_tab.dart:114 | Open: backlog 1 |
| AUV-12 | High | Turning off a feature flag hides the only controls of automations that keep running in the EA (Zones, basket standing rules). | trade_zone_strip.dart; execution_tab.dart; feature_flag_catalog.dart | Open: backlog 2 |
| AUV-13 | Medium | Nothing notifies the trader when an automation acts, and the app contradicts itself about where alerts are evaluated. | main_screen.dart:165-166; alert_notifier.dart | Open: backlog 2 |
| AUV-14 | Medium | Automation state uses about eight vocabularies, and one colour rule renders "Waiting for EA" and "Offline" exactly like "Off". | strategy_deploys_status.dart:80; pair_averages_section.dart:1575 | Open: backlog 2 |
| AUV-15 | Medium | Optimistic automation switches have no pending state, roll back on one error code only, and stay unconfirmed while the account is flat. | websocket_service.dart:92-99; dashboard_notifier.dart:2350-2356 | Open: backlog 2 |
| AUV-16 | Medium | What survives an EA restart, and which automation wins when two overlap, is not stated where automations are armed. | BridgeEA.mq5:1407, 1419-1421 | Open: backlog 2 |
| AUV-17 | Medium | Offline queue tiles name the command type but not whether it arms or disarms or the amount (the stale-switch part applies only while connected with a backlog). | websocket_service.dart:667; command_queue_indicator.dart | Open: backlog 2 |
| AUV-18 | Medium | Assistant proposals that flip breakeven or Auto-Strategy are marked applied once sent and the assistant is fed unverified rule state (a confirm dialog already exists, per the verifier). | assistant_proposal_card.dart:126, 141-154; dashboard_notifier.dart:415; qAssistant.schema.ts:138-141 | Open: backlog 2 |
| AUG-1 | Critical | Auto-Strategy state is reported only after a toggle, so the Dashboard can show Off while the EA is armed, including after the app's own Restart Bridge. | BridgeEA.mq5:1429-1442, 2545-2556; dashboard_notifier.dart:1213 | Open: backlog 1 |
| AUG-2 | Critical | Standing strategies and dormant grids read as running regardless of the Auto-Strategy gate, and the gate is one tap with incomplete copy. | BridgeEA.mq5:1529-1556; strategy_deploys_status.dart:79-85 | Partly fixed (Tranche 1): deploy copy now mentions the gate; status and dormant-grid text still ignore it, backlog 1 and 2 |
| AUG-3 | Critical | VWAP Fade watchers are armed but invisible and cannot be stopped from the app, and the form gave two false stop instructions. | StrategyZ_VWAP.mqh:462-466, 172-173; strategy_z_vwap_form.dart:189, 425 | Partly fixed (Tranche 1): stop and loss-limit copy now true; watchers still invisible and unstoppable, backlog 1 |
| AUG-4 | Critical | The Hedge All confirmation stated a hard-coded -$50 abort that the app never checked (shipped config 20, 0 means none). | rescue_arm_dialog.dart:106-121; positions_tab.dart:970-984 | Fixed (Tranche 1) |
| AUG-5 | High | Plan-lock and Zone strips never appear on a single-account Dashboard, and disappear when the Accounts block is hidden. | command_bar_screen.dart:526; dashboard_tab.dart:167-173; dashboard_blocks.dart:36-42 | Open: backlog 2 |
| AUG-6 | High | Alert rules can look armed while they are not stored, not evaluated or not delivered. | dashboard_notifier.dart:1849-1855; android_app/lib/features/activity/widgets/alerts_panel.dart:24-37 | Open: backlog 2 |
| AUG-7 | High | Zone "Alert me" promises an app notification that is never produced. | trade_zone_card.dart:71; wsServer.ts:1498 | Open: backlog 2 |
| AUG-8 | High | The offline protective queue cannot be reached from almost every protective control, and the one control that reaches it queues silently. | dashboard_tab.dart:963/991/1032/1069; strategy_deploys_card.dart:46; queueable_commands.dart:30-31 | Open: backlog 2 |
| AUG-9 | Medium | The Profit Cycle dialog prints an 80%/20% split compiled into the app and sends 2 of 8 schema fields. | unmanaged_position_card.dart:797, 853-860 | Open: backlog 1 |
| AUG-10 | Medium | The bridge records equity history and serves GET_EQUITY_HISTORY, but the app never asks for it. | android_app/lib/core/network/websocket_service.dart (no sender); docs/IMPROVEMENT_PLAN.md:193 | Open: backlog 2 |
| AUG-11 | Medium | Assistant proposals drop half the bridge's command set silently, and four kinds read "Sent" before the EA confirms. | android_app/lib/core/utils/assistant_context.dart:63-71; dashboard_notifier.dart:590-599 | Open: backlog 2 |
| AUG-12 | Medium | No single place answers "what is armed right now", although a read-only sheet could be built from state the app already holds. | android_app/lib/core/layout/block_layout.dart | Open: backlog 2 |
| AUG-13 | Medium | trailingStop is in the schema and Dart models for VWAP Fade, Night Scalp and Swing, but no form can set it. | dashboard_notifier.dart:1423-1429, 1471-1483, 1499-1507; strategy_x_grid_form.dart:1033-1034 | Open: backlog 2 |
| AUG-14 | Medium | The recommender's verdict is computed and broadcast but never shown, and RecommendationCard is dead code with stale copy. | execution_tab.dart:55-61; recommendation_card.dart:221-222 | Open: backlog 2 |
| AUG-15 | Medium | Notifications carry no payload, tap target or action, and the keep-alive notification is static. | android_app/lib/features/main/screens/main_screen.dart:148; AndroidManifest.xml | Open: backlog 2 |
| AUG-16 | Medium | The trading-plan editor handles one window only (multi-window plans are flattened on save), has no overnight session and hides three fields the bridge sends. | android_app/lib/features/plan/screens/trading_plan_screen.dart | Open: backlog 2 |
| AUG-17 | Medium | Trade history asks for a fixed 1000 rows, filters on the phone and cannot show results per automation (sending `since` does not fix truncation, per the verifier). | android_app/lib/features/activity/screens/trade_history_screen.dart | Open: backlog 2 |
| AUG-18 | Medium | Manual Risk Guard is Settings-only with no hint on unprotected hand-opened trades, Help has no automation terms and several docs are stale. | settings_tab.dart:214; recommendation_card.dart:221-222 | Open: backlog 2 |

Further items raised by the verifiers. These are not part of the 36 above.

| ID | Severity | Finding | Evidence | Status |
|---|---|---|---|---|
| AUV-V1 | Not graded | Protective queueable commands cannot be queued from their own controls while offline. | Not in digest | Open: backlog 2 |
| AUV-V2 | Not graded | The VWAP Fade form presented a 3-loss daily limit that does not stop an armed watcher. | Not in digest | Fixed (Tranche 1) |
| AUV-V3 | Not graded | One-shot basket commands in the Basket panel also misstated their scope. | emergency_actions_panel.dart:381-386 | Fixed (Tranche 1) |
| AUV-V4 | Not graded | Planned bridge validation of EA frames would hide parked grids unless DORMANT and ARMED are added to the TRADE_UPDATE enum first. | vps_bridge/src/schemas/types.ts:1078; tradeUpdate.schema.ts | Open: backlog 1 |
| AUV-V5 | Not graded | The pinned strategy-deploys card keeps showing "Watching" with an active Stop button for a terminal that has gone offline. | Not in digest | Open: backlog 2 |
| AUV-V6 | Not graded | The existing persistent trade journal and Trade History screen should be the base of the automation log. | Not in digest | Open: backlog 1 |
| AUG-V1 | Not graded | The VWAP Fade loss limit did not stop an armed watcher and used a hard-coded "3". | strategy_z_vwap_form.dart:189, 425 | Fixed (Tranche 1) |
| AUG-V2 | Not graded | A queued Auto-Strategy OFF or breakeven change flips the switch optimistically, and nothing reverts it if the command expires or fails. | Not in digest | Open: backlog 2 |
| AUG-V3 | Not graded | The standing-deploy confirmation promises "across EA restarts" but the gate it depends on resets on every EA start. | Not in digest | Partly fixed (Tranche 1): copy now mentions the gate; full truth needs the gate in the handshake, backlog 1 |
| AUG-V4 | Not graded | The assistant marks a proposal "Sent" without checking whether the send succeeded. | Not in digest | Open: backlog 2 |
| AUG-V5 | Not graded | The only on-screen reader of the Auto-Strategy gate sits in a block the trader can hide. | Not in digest | Open: backlog 2 |

## 2. Trade safety and truthfulness

| ID | Severity | Finding | Evidence | Status |
|---|---|---|---|---|
| UXT-1 | Critical | The on-chart order builder (and the floating trade bar) sized lots from a pip distance as if it were ticks, about 10x the lot on 3/5-digit symbols, while the confirm showed the intended risk. | android_app/lib/features/activity/widgets/chart_order_overlay.dart:485; android_app/lib/core/utils/risk_calculator.dart:29 | Fixed (Tranche 1) |
| UXT-2 | High | The Scale In sheet understated new risk about 10x, accepted a wrong-side stop on a market order and did not wait for a live price. | android_app/lib/features/positions/widgets/sheets/scale_in_sheet.dart:80, 81 | Fixed (Tranche 1) |
| UXP-1 | Critical | The App Lock gate sat inside the home route, so pushed routes (Settings, chart order builder, Assistant) and open dialogs stayed usable after resume. | android_app/lib/app.dart:88, 40 | Fixed (Tranche 1) |
| AUT-1 | Critical | The MT5 on-chart panel confirms with a modal MessageBox inside OnChartEvent, suspending the kill-switch, virtual SL/TP and socket loop while it is open. | mt5_ea/ControlPanel.mqh:120-122, 27-28 | Open: backlog 1 |
| DOC-1 | High | The default Dashboard "Open positions" card counted EA-managed positions only and printed "Nothing open." while hand-opened positions existed. | android_app/lib/features/dashboard/widgets/experimental_dashboard.dart:151, 165-168 | Fixed (Tranche 1) |
| RDM-1 | High | The Hedge All confirm dialog still stated a hard-coded "-$50, set by InpRescueMaxLossMoney" although the fix was marked implemented. | Not in digest | Fixed (Tranche 1) |
| UXC-1 | High | The order ticket hides the target account and LIVE/DEMO badge, because the shell removes the account chip on Execution. | android_app/lib/features/main/screens/main_screen.dart:488; android_app/lib/features/dashboard/widgets/accounts_block.dart:395-397 | Open: backlog 3 |
| UXC-2 | High | Four standing rules that close positions automatically arm on a single switch tap with no confirmation. | Not in digest | Open: backlog 2 |
| UXC-3 | High | Closing flows (Reduce-to-100%, Stop cycle, Stop rescue "Close both sides", Stop strategy and close) bypass confirmDestructiveAction. | Not in digest | Open: backlog 4 |
| UXC-4 | High | Confirmations that use the shared helper still omit the blast radius that Rule 5 requires. | Not in digest | Open: backlog 4 |
| UXC-5 | Medium | The default "New look" under-reports: "Open positions" counted EA legs only, the risk meter lost its fallback, and Floating is printed without context. | Not in digest | Partly fixed (Tranche 1): the Open positions card is fixed; risk-meter fallback and Floating remain, backlog 4 |
| UXC-6 | High | Positions said "No open positions or pending orders" with an "Open a trade" button before the EA had reported, and a test pinned it. | android_app/lib/features/positions/screens/positions_tab.dart:514-515, 841-859 | Partly fixed (Tranche 1): list and live monitor now say the EA has not reported; summary tile tri-state was planned but not changed, backlog 4 |
| UXC-8 | High | PANIC, the lockout banner and the connection banner disappear on Settings, and PANIC is also gone on Execution, though the docs promise "all 5 tabs". | android_app/lib/features/main/screens/main_screen.dart:322-328, 467-470 | Open: backlog 3 |
| UXC-14 | High | State and feedback are optimistic or missing: switches show what this phone last asked, rollback covers one error code, and there is no in-flight state. | Not in digest | Open: backlog 2 |
| UXP-2 | High | On-chart order lines use a private price scale over a live TradingView chart with no cue that the two are unrelated. | Not in digest | Open: backlog 3 |
| UXP-3 | High | EA risk settings never say which account they write to, and app-wide and per-account scope are unlabelled. | android_app/lib/features/settings/screens/settings_tab.dart:195-198; android_app/lib/features/dashboard/state/dashboard_notifier.dart:926-927 | Open: backlog 3 |
| UXP-4 | High | An EA settings write that times out leaves the section stuck with a spinner, disabled fields and no Retry or Discard. | android_app/lib/features/settings/widgets/ea_tuning_section.dart:415-419, 127 | Open: backlog 3 |
| UXP-5 | Medium | The kill switch is defined three different ways, and its Apply dialog does not show what is changing. | Not in digest | Open: backlog 3 |
| UXP-6 | High | The Assistant proposal card says "Applied." for commands that were only sent, including switching auto-trading on. | Not in digest | Open: backlog 2 |
| UXP-14 | Medium | App Lock has no attempt limit, no recovery path and no recents privacy, and it accepts PINs its own pad cannot type. | Not in digest | Open: backlog 8 |
| UXP-15 | Medium | Loading and offline are shown as "nothing here" in News, Trade history, TradingView and the equity curve. | Not in digest | Open: backlog 4 |
| UXT-5 | Medium | Only the Manual ticket has an in-flight and outcome state; every other deploy flashes _submitting around a synchronous call. | Not in digest | Open: backlog 3 |
| UXT-6 | Medium | Stale-price, plan-lock and drawdown gates exist only on the Manual ticket, and other senders act on a snapshot taken before their dialog. | Not in digest | Open: backlog 3 |

## 3. Design system and contrast

| ID | Severity | Finding | Evidence | Status |
|---|---|---|---|---|
| TOK-1 | High | White was hard-coded as the on-colour for positive, negative and brand fills (BUY/SELL label, safety-lockout banner, swipe backgrounds, chart line tags), at 1.7-3.8:1 in dark designs. | android_app/lib/features/execution/screens/command_bar_screen.dart:1946-1947; android_app/lib/core/theme/app_theme.dart:60-61 | Fixed (Tranche 1) |
| TOK-2 | High | 35 call sites read ColorScheme slots that app_theme.dart never assigned (onSurfaceVariant x30, tertiary, tertiaryContainer, inverse*). | android_app/lib/core/theme/app_theme.dart:54-85; android_app/lib/features/positions/widgets/rescue_panel.dart:98-100 | Fixed (Tranche 1) |
| TOK-3 | Medium | `errorContainer.withValues(alpha: 0.4)` at 5 sites puts secondary-coloured 12px text on 40% negative behind risk disclosures and EA refusals. | Not in digest | Open: backlog 6 |
| TOK-4 | High | Rule 7 ("check both themes") has no machine check: 72 of 82 widget-test files pump an un-themed MaterialApp. | Not in digest | Partly fixed (Tranche 1): test/support/pump_app.dart added; old tests still pump un-themed MaterialApp, backlog 5 |
| TOK-5 | Medium | Buy/Sell selection is coloured three different ways, and some component themes exist only in one look. | Not in digest | Open: backlog 4 |
| TOK-6 | Medium | Theme-invariant category colours are used as text and icon colours and fail contrast in one brightness each. | Not in digest | Open: backlog 6 |
| TOK-7 | Medium | Tabular figures are opt-in per call site: only displaySmall carries the feature, and 47 of 66 number-formatting UI files lack it. | Not in digest | Open: backlog 4 |
| TOK-8 | Medium | Two colour vocabularies serve the same semantics (274 colorScheme reads beside 589 token reads), and `outline` colours text in 91 of 111 reads. | Not in digest | Open: backlog 4 |
| TOK-9 | Medium | 58 literal corner radii bypass AppShape, so the same panel family renders at 12 next to 16. | Not in digest | Partly fixed (Tranche 1): ui_scan ratchet now caps literal radii (baseline 56); the literals remain, backlog 4 |
| TOK-10 | Medium | Spacing tokens are the minority: 827 literal spacing constructs (249 off the documented scale) against 387 AppSpacing reads. | Not in digest | Open: backlog 4 |
| TOK-11 | Medium | The accent-panel recipe is copy-pasted with brightness branching in 7 widgets, and the fill tint is re-implemented with fixed alphas in 9 places. | Not in digest | Open: backlog 4 |
| TOK-12 | Medium | Eight money labels hard-code `$` next to live account-currency figures and inputs. | Not in digest | Open: backlog 3 |
| TOK-13 | Low | Typography drifts at call sites: 23 literal font sizes, 104 ad-hoc weight overrides and 42 raw TextStyle constructors. | Not in digest | Partly fixed (Tranche 1): ui_scan ratchet now caps literal font sizes (baseline 23); weight overrides and raw TextStyles remain, backlog 4 |
| TOK-14 | Low | Gaps in the central component themes are patched at call sites (5 Theme wrappers, 51 isDense, 52 contentPadding, 33 styleFrom, 34 Dividers). | Not in digest | Open: backlog 4 |
| TOK-15 | Low | DESIGN_SYSTEM.md scale tables no longer describe the code (5 vs 11 type styles, 2 vs 9 motion durations, a spacing step that does not exist). | Not in digest | Open: backlog 7 |
| TOK-16 | Low | Theme-layer API nits: a late ThemeModeNotifier load can overwrite a fresh choice, and ThemeExtensions have no value equality. | Not in digest | Open: backlog 4 |
| DOC-4 | High | The doc promises light accents stay "equally legible", but the contrast test accepted 2.5-3:1 and white labels sat on accent fills. | Not in digest | Partly fixed (Tranche 1): on-accent white replaced and onPositive/onNegative tested at 4.5:1; other thresholds and light accents remain, backlog 6 |

## 4. Accessibility

| ID | Severity | Finding | Evidence | Status |
|---|---|---|---|---|
| A11Y-1 | High | The one-tap BUY/SELL button painted white text on the profit/loss fill (1.74-3.76:1 in every dark design), and 13 side/danger buttons follow three different on-colour styles. | Not in digest | Partly fixed (Tranche 1): BUY/SELL now uses onPositive/onNegative; the three on-colour styles across side/danger buttons remain, backlog 4 |
| A11Y-2 | Medium | Order-ticket size, stop-loss and take-profit fields have no programmatic label, and the size unit depends on a tint-only selector. | Not in digest | Open: backlog 6 |
| A11Y-3 | High | Chronograph PIN keys and Buy/Sell quote cells were announced as buttons but exposed no tap action. | android_app/lib/features/lock/screens/lock_screen.dart:257-260, 267 | Fixed (Tranche 1) |
| A11Y-4 | High | Screen readers were told "Drawdown used: 0.0 of 100.0" when the drawdown reading was unknown. | android_app/lib/features/dashboard/screens/dashboard_tab.dart:525-526; android_app/lib/widgets/charts/ring_progress_chart.dart:53 | Fixed (Tranche 1) |
| A11Y-5 | High | Closing a single managed position was swipe-only, with no tappable or semantic alternative. | android_app/lib/features/positions/widgets/position_group_card.dart:1093-1095, 1131 | Fixed (Tranche 1) |
| A11Y-6 | High | The contrast loop checks five pairs on `surface` at thresholds of 3 and 2.5, so 67 failing token pairs (63 in light palettes) pass. | android_app/test/app_design_test.dart:35-37; docs/DESIGN_SYSTEM.md:35-37 | Open: backlog 6 |
| A11Y-7 | High | No guideline-based accessibility test exists, the shell was never rendered under a real theme or at phone width, and there was no shared harness. | Not in digest | Partly fixed (Tranche 1): pump_app harness and all-looks sweep added; a guideline-based test remains, backlog 6 |
| A11Y-8 | Medium | Trade-affecting controls sit below the 48 dp target by design, and the minimum is neither a token nor tested. | Not in digest | Open: backlog 6 |
| A11Y-9 | Medium | There is no text-scale policy: scalable text sits in fixed-height boxes and money figures are shrunk back by FittedBox. | Not in digest | Open: backlog 6 |
| A11Y-10 | Medium | Order validation errors and order status are shown but never announced (2 live regions in the whole app). | Not in digest | Open: backlog 6 |
| A11Y-11 | Medium | 14 switches and 6 icon buttons reach the semantics tree with no name, including automation toggles and zone steppers. | Not in digest | Open: backlog 6 |
| A11Y-12 | Medium | Buy/Sell, %/Lots and other trade selectors signal the selected option by tint alone (12 selectors). | Not in digest | Open: backlog 6 |
| A11Y-13 | Low | The equity curve has no text alternative, and regime and segmented bars are partly colour-keyed. | Not in digest | Open: backlog 6 |
| A11Y-14 | Medium | The design system has no accessibility contract, the roadmap marks accessibility unscheduled, and the cited UI audit script is not in the repo. | Not in digest | Open: backlog 6 |
| A11Y-15 | Low | Reduce-motion is honoured at 7 of 15 authored animation sites, not "everything" as the design system states. | Not in digest | Open: backlog 6 |
| UXC-7 | High | Swipe-left was the only way to close one EA-managed leg, and it shares its axis with tab paging. | Not in digest | Partly fixed (Tranche 1): a Close button was added; the swipe still shares its axis with tab paging, backlog 6 |
| UXC-16 | Medium | Trade controls on Positions are 30-34 dp tall with FittedBox-shrunk labels, bars have fixed heights, and there is no landscape or tablet layout. | Not in digest | Open: backlog 6 |
| UXT-14 | Medium | Controls that change risk, sign or ladder contents have tap targets below 48 dp. | Not in digest | Open: backlog 6 |

## 5. Forms

| ID | Severity | Finding | Evidence | Status |
|---|---|---|---|---|
| UXT-3 | High | Decimal comma was not handled in 38 numeric fields (26 of them in the trade lane, 11 files), despite the design rule. | docs/DESIGN_SYSTEM.md:428; android_app/lib/features/dashboard/widgets/standing_strategy_form_parts.dart:52 | Partly fixed (Tranche 1): StandingNumberField and 28 trade-lane fields fixed; 16 fields in settings, pair averages and zones remain (ui_scan rule decimal_field_without_formatter), backlog 4 |
| UXT-4 | High | Form.validate() skipped collapsed Grid form sections, and values are then read with double.parse. | android_app/lib/features/dashboard/widgets/strategy_x_grid_form.dart:1752, 1778 | Partly fixed (Tranche 1): maintainState added so collapsed sections validate; double.parse re-reads remain, backlog 4 |
| UXT-7 | Medium | 8 of 46 spot-checked limits are looser in the app than in the bridge schema, and nothing keeps them in sync. | Not in digest | Open: backlog 7 |
| UXT-8 | High | No machine check guards form behaviour: 0 tap-target tests, 0 schema parity, and comma entry and double-send are each tested for one form. | Not in digest | Partly fixed (Tranche 1): decimal-field rule now ratcheted in ui_scan; tap-target, schema-parity and double-send checks remain, backlog 7 |
| UXT-9 | Medium | There is no shared bottom-sheet scaffold: 5 padding recipes, 3 scroll strategies, 9 of 27 drag handles and 0 unsaved-changes guards. | Not in digest | Open: backlog 4 |
| UXT-10 | Medium | Confirmation dialogs are hand-built 41 times and disclose different things, and multi-order deploys can confirm without lots or money. | Not in digest | Partly fixed (Tranche 1): ui_scan ratchet stops new hand-rolled confirms (baseline 41); existing ones remain, backlog 4 |
| UXT-11 | Medium | Validation feedback uses six timings, one error line per form, unexplained disabled buttons and no scroll-to-first-error. | Not in digest | Open: backlog 4 |
| UXT-12 | Medium | The same concept is built differently in every form, so a shared form kit is needed. | Not in digest | Open: backlog 4 |
| UXT-13 | Medium | No trade form has a Next/Done focus chain or dismiss behaviour, and the primary action scrolls away in five forms. | Not in digest | Open: backlog 4 |
| UXT-16 | Low | Progressive disclosure, remembered values and reset are inconsistent, and duplicated helpers and a dead widget remain. | Not in digest | Open: backlog 4 |

## 6. Component duplication and file size

| ID | Severity | Finding | Evidence | Status |
|---|---|---|---|---|
| CMP-1 | Medium | 25 whole-state ref.watch(dashboardProvider) calls rebuild Positions, strategy forms and settings sections on every telemetry frame. | Not in digest | Open: backlog 4 |
| CMP-3 | Medium | The apply-to-EA-and-wait state machine is copied 9 times and has drifted (4 copies skip the timer cancel and the mounted check). | Not in digest | Open: backlog 4 |
| CMP-4 | Medium | Heavy work and eager lists run inside per-frame builds (Positions regrouping and sorting, Strategy X grid plan recompute). | Not in digest | Open: backlog 4 |
| CMP-5 | Medium | "New look" is the shipped default but is still built like an experiment, with stale TEST ONLY docs, two gating mechanisms and unreachable headers. | Not in digest | Open: backlog 4 |
| CMP-6 | Medium | Eight copies of the numeric edit dialog share a parse line but diverge in range wording, lack an input formatter and never dispose controllers. | Not in digest | Open: backlog 4 |
| CMP-7 | Medium | 41 hand-rolled yes/no dialogs sit beside confirmDestructiveAction, and the order-placing "Scale in?" flow exists twice. | Not in digest | Partly fixed (Tranche 1): ui_scan ratchet stops new hand-rolled confirms (baseline 41); existing ones and the duplicate flow remain, backlog 4 |
| CMP-8 | Medium | 26 chip/pill/badge classes follow at least 9 visual recipes, and the two P&L pills on one Positions card format money differently. | Not in digest | Open: backlog 4 |
| CMP-9 | Medium | One shared NoticeBanner with 7 call sites stands beside 18 feature-level notice and banner classes in five recipes. | Not in digest | Open: backlog 4 |
| CMP-10 | Medium | Settings shows a Price/Points Calculator switch that no widget reads, and three lib files are reachable only from tests. | Not in digest | Open: backlog 4 |
| CMP-11 | Medium | ea_tuning_section.dart (2,464 lines) holds four public sections and nine near-identical row classes, and "pending" is drawn two ways. | Not in digest | Open: backlog 4 |
| CMP-12 | Medium | There is no shared empty or loading state: at least 17 inline empty renderings in 14 files, five text styles and no skeleton pattern. | Not in digest | Open: backlog 4 |
| CMP-13 | Medium | 27 showModalBottomSheet calls in 19 files use five flag combinations with hand-written safe-area, keyboard and padding handling. | Not in digest | Open: backlog 4 |
| CMP-14 | Medium | Card and collapsible-panel primitives are forked: 35 raw Card( in 22 files and five copies of the accent-fill rule. | Not in digest | Open: backlog 4 |
| CMP-15 | Medium | Ten lib files exceed 1,000 lines, shared primitives live inside feature files, and no size or layering budget is enforced. | Not in digest | Open: backlog 4 |
| CMP-16 | Low | Stat tiles and label/value rows are re-implemented per screen (two shared tiles, a dozen private ones, six row classes). | Not in digest | Open: backlog 4 |

## 7. Tests and CI

| ID | Severity | Finding | Evidence | Status |
|---|---|---|---|---|
| TST-1 | Medium | Prerelease APKs are published on every push without waiting for analyze or test. | Not in digest | Open: backlog 8 |
| TST-2 | High | The release keystore and its passwords are committed, and three documents describe three different states. | android_app/android/app/build.gradle.kts:63-66; android_app/android/.gitignore:19 | Open: backlog 8 |
| TST-3 | Medium | Most widget tests render a theme and a viewport the shipped app never has. | Not in digest | Partly fixed (Tranche 1): pump_app harness added; old tests still pump un-themed MaterialApp, backlog 5 |
| TST-4 | High | There is no visual regression layer (no goldens, no design x theme x text-scale matrix), and 6 of 10 design/brightness combinations were never rendered. | docs/DESIGN_SYSTEM.md:469-470; android_app/test/experimental_design_screens_test.dart:26-33 | Partly fixed (Tranche 1): all-looks sweep renders every tab in all 10 combinations at 1.0x and 1.3x; goldens remain, backlog 5 |
| TST-5 | High | The App Lock gate, the copy-trade target editor and settings backup have no widget tests. | Not in digest | Partly fixed (Tranche 1): App Lock gate tested (app_lock_gate_test.dart); copy-trade editor and backup still untested |
| TST-6 | High | There is no automated accessibility gate, and the only contrast check lets nine sub-AA token pairs pass. | Not in digest | Open: backlog 6 |
| TST-7 | Medium | The test harness is copy-paste: 41 private fake sockets, 28 local pump helpers and three teardown idioms. | Not in digest | Partly fixed (Tranche 1): shared pump_app added; fake sockets and local helpers remain, backlog 5 |
| TST-8 | Medium | There is no clock seam: 55 DateTime.now() calls in lib make time-driven UI untestable through pump. | Not in digest | Open: backlog 5 |
| TST-9 | Low | flutter-ci did not run on pushes to main, and its path filter misses two inputs its own tests read. | Not in digest | Partly fixed (Tranche 1): flutter-ci now runs on main; the path-filter change is not in the Tranche 1 change list, backlog 8 |
| TST-10 | Medium | CI yields one pass/fail bit: no coverage, no test report, no failure artifacts and no job timeout. | Not in digest | Partly fixed (Tranche 1): timeouts added; coverage, reports and artifacts remain, backlog 8 |
| TST-11 | Medium | The analyzer runs flutter_lints defaults only, and the async-safety and strictness rules the repo's notes ask for are off. | Not in digest | Open: backlog 8 |
| TST-12 | Low | Formatting is checked but can never fail. | Not in digest | Open: backlog 8 |
| TST-13 | Medium | The Flutter toolchain is pinned in two places, downloaded unverified and resolved without enforcing the lockfile. | Not in digest | Open: backlog 8 |
| TST-14 | Medium | Test mechanics are fragile: contradictory pumpAndSettle rules, real sockets and sleeps, text and positional finders, hidden static state. | Not in digest | Open: backlog 5 |
| TST-15 | Low | Only two design rules were machine-enforced, with no ratchet for spacing, radius, type, motion or tooltips, and the UI audit was not in CI. | Not in digest | Partly fixed (Tranche 1): ratcheted ui_scan.py and test/ui_rules_test.dart added; spacing, motion and tooltip rules remain, backlog 4 |
| TST-16 | Low | There is no dependency or workflow update automation: no Dependabot, CODEOWNERS or pull-request template. | Not in digest | Open: backlog 8 |
| CMP-2 | High | There is no component gallery, zero golden tests and (before Tranche 1) no shared test harness. | Not in digest | Partly fixed (Tranche 1): shared harness added; gallery and goldens remain, backlog 5 |
| UXC-10 | High | No automated check saw the default look at phone width, at large text or against tap-target size. | Not in digest | Partly fixed (Tranche 1): sweep renders every look at phone width at 1.0x and 1.3x; tap-target check remains, backlog 6 |
| AUT-7 | High | Every push publishes an installable APK with no test verdict, and age-only pruning can delete the last good build. | Not in digest | Open: backlog 8 |
| AUT-8 | Medium | Release signing falls back to a keystore committed in the repo, and the workflow prints the certificate fingerprint without asserting it. | Not in digest | Open: backlog 8 |
| AUT-9 | High | Trigger filters leave whole classes of change unchecked: app- or EA-side wire edits, the shared fixture and design reference, and every PowerShell script. | .github/workflows/vps-bridge-ci.yml:4-14; .github/workflows/flutter-ci.yml:11-20 | Partly fixed (Tranche 1): flutter-ci on main, permissions and timeouts added; cross-tier and script triggers remain, backlog 8 |
| AUT-10 | Medium | The version rule is machine-checked for the app only, and the bridge lockfile already disagrees with package.json. | Not in digest | Open: backlog 7 |
| AUT-15 | Medium | GUI regressions have no visual or accessibility gate: 0 golden tests, 0 guideline tests, a non-blocking format check and default lints. | Not in digest | Open: backlog 5 |

## 8. Scripts, supervisor and MT5 panel

| ID | Severity | Finding | Evidence | Status |
|---|---|---|---|---|
| AUT-3 | High | restart-bridge.ps1 had an unreachable not-a-git-repo branch under PowerShell 5.1, could open Notepad (npm.ps1) instead of relaunching, and did not verify the start. | vps_bridge/scripts/restart-bridge.ps1:105-107, 163-169 | Fixed (Tranche 1) |
| AUT-4 | High | The supervisor status file has no heartbeat, so the app's Restart-bridge request is refused 15 s after every start and the chart label keeps showing RUNNING. | vps_bridge/src/supervisor.ts:167-183, 313-316 | Open: backlog 1 |
| AUT-5 | Medium | A panel command is never consumed, so every supervisor start re-applies the last STOP or RESTART two seconds after spawning the bridge. | Not in digest | Open: backlog 1 |
| AUT-6 | Medium | The MT5 panel never shows whether the kill-switch is latched or the EA is connected, and Reset Safety Lockout is always armed. | Not in digest | Open: backlog 1 |
| AUT-12 | Medium | The deploy flow restarts the bridge before copying the EA, always ends with the same success sentence, verifies nothing and leaves no log. | Not in digest | Open: backlog 8 |
| AUT-13 | High | restart-bridge.ps1 and setup-windows.ps1 do an unscoped process kill, a pull and install that can dirty the checkout, and register a task with default settings. | Not in digest | Open: backlog 8 |
| AUT-14 | Medium | The MT5 panel layout is fixed pixels with stock colours, white-on-orange text at 2.33:1 and a status label with no backdrop. | Not in digest | Open: backlog 6 |
| AUT-16 | Low | There is no single entry point: verification lives as Linux-only command blocks in three documents, and stale generated files remain. | Not in digest | Open: backlog 8 |

## 9. Claude tooling

| ID | Severity | Finding | Evidence | Status |
|---|---|---|---|---|
| SKL-1 | Critical | Bridge CI ran a wire-audit script under .claude/skills that is not in the tree. | .github/workflows/vps-bridge-ci.yml:44-46, 5-7 | Fixed (Tranche 1) |
| SKL-2 | High | The UI audit that Phase 2 gates on is missing, and the design rules it should enforce already have live violations. | docs/IMPROVEMENT_PLAN.md:254; android_app/lib/features/activity/widgets/draggable_chart_line.dart:67 | Partly fixed (Tranche 1): ratcheted tool/ui_scan.py replaces it; violations at baseline (for example 3 strategy letter codes) remain, backlog 4 |
| SKL-3 | Medium | The documented command of the personal ui-ux-pro-max skill could not run on this machine. | Not in digest | Fixed (Tranche 1) |
| SKL-4 | Medium | Generic skill output contradicts the project design system, and no rule says which wins. | Not in digest | Fixed (Tranche 1) |
| SKL-5 | Medium | There was no project UI skill and no UI rules in CLAUDE.md, so nothing routed an agent to the design system. | Not in digest | Fixed (Tranche 1) |
| SKL-6 | Medium | The feature-flag rule is guarded by a hand-bumped count, and a new flag or block needs about ten coordinated edits with no scaffold. | Not in digest | Open: backlog 7 |
| SKL-7 | Medium | There is no project Claude configuration (no settings.json, hooks or allowlist), and sessions start one level above the repo. | Not in digest | Fixed (Tranche 1): .claude/settings.json with allowlist and post-edit hook; sessions must start in MetaTraderX\ for it to load |
| SKL-8 | Low | The generic skill's --persist option would plant a competing "Global Source of Truth" in or above the repo, and nothing prevents it. | Not in digest | Open: backlog 8 |
| SKL-9 | Medium | CLAUDE.md named a command that does not exist and has an incomplete version rule, and 33 code comments cite sections it no longer contains. | Not in digest | Partly fixed (Tranche 1): command fixed and UI rules added; version rule and stale comment citations remain, backlog 7 |
| SKL-10 | Low | Plans tell the next session to load the metatraderx and wire-command skills, which were not present. | Not in digest | Fixed (Tranche 1) |
| SKL-11 | High | The design system has no touch-target rule, code shrinks targets, and the generic skill's summary gives the iOS number. | Not in digest | Open: backlog 6 |
| SKL-12 | Medium | "Check both themes" had no harness, and most widget tests run un-themed and fall back to dark. | Not in digest | Partly fixed (Tranche 1): pump_app harness added; old tests still un-themed, backlog 5 |
| SKL-13 | Low | The generic skill's `--stack flutter` output is generic, inconsistent, misaligned with this app and empty for the CI's Flutter version. | Not in digest | Open: backlog 8 |
| SKL-14 | Medium | Documented verification commands assume a Linux sandbox and fail on this Windows machine. | Not in digest | Partly fixed (Tranche 1): skills and CLAUDE.md give Windows forms; older plan docs still say python3 |
| SKL-15 | Medium | Adding a design or a Settings entry is described as one step, and the unstated checks need scaffold skills. | Not in digest | Open: backlog 7 |
| AUT-2 | High | This working copy had no .claude/ directory, so the CI wire-audit script, the UI-audit script and all five skills the docs rely on were missing. | Not in digest | Partly fixed (Tranche 1): check_wiring.py, ui_scan.py and three skills recreated; metatraderx-bridge-ops and jwt-401-troubleshooting remain, backlog 8 |
| AUT-11 | Medium | CLAUDE.md gave a command that does not exist, omits every check the repo runs, sits below the session root, and 79 source comments cite its rules. | Not in digest | Partly fixed (Tranche 1): command fixed and UI rules added; session root and stale citations remain, backlog 7 |
| RDM-2 | High | The project skills and audit scripts that the docs and bridge CI depend on were not in this working copy, and the UI audit gated nothing in CI. | Not in digest | Partly fixed (Tranche 1): wire audit, UI scan and three skills recreated; two ops skills remain, backlog 8 |
| RDM-13 | Medium | CLAUDE.md had no UI rules and named a command that does not exist, and other docs assume one Linux container. | Not in digest | Partly fixed (Tranche 1): UI rules and command fixed; Linux-only docs remain, backlog 7 |

## 10. Design-doc drift

| ID | Severity | Finding | Evidence | Status |
|---|---|---|---|---|
| DOC-2 | High | DESIGN_SYSTEM.md specifies the classic layer, but the app ships the undocumented "New look" by default, and comments still call it test-only. | Not in digest | Open: backlog 7 |
| DOC-3 | High | The destructive-confirmation and haptics rules are written as invariants but nothing enforced them, and closing actions and order sends hand-roll dialogs. | Not in digest | Partly fixed (Tranche 1): ui_scan now ratchets raw haptics (0) and hand-rolled confirms (41); existing dialogs remain, backlog 4 |
| DOC-5 | Medium | DESIGN_SYSTEM.md has no machine check: the one doc-facing test pins 18 of 130 colours, and CI never runs on a docs-only change. | Not in digest | Open: backlog 7 |
| DOC-6 | Medium | The token table prescribes surfaceRaised for chart tracks while declaring it identical to surface in light mode, so the default risk meter's track is invisible there. | Not in digest | Open: backlog 6 |
| DOC-7 | Medium | The AI Assistant section says "fully on-device, no LLM, no network call", but the shipped Assistant sends every question to an LLM through the bridge. | Not in digest | Fixed (Tranche 1) |
| DOC-8 | Medium | "Execution is the only place in the nav that can open a position" is false and repeated in code comments, and PANIC visibility is described three ways. | Not in digest | Open: backlog 7 |
| DOC-9 | Medium | The Dashboard default-block list disagrees with the block registry, with the registry's own comment and with itself. | Not in digest | Open: backlog 7 |
| DOC-10 | Medium | 274 ColorScheme reads go through a 21-slot bridge the doc never describes, and 35 of them hit slots the bridge never set. | Not in digest | Partly fixed (Tranche 1): the unset slots are now mapped; the doc still does not describe the bridge, backlog 7 |
| DOC-11 | Low | The doc's motion rules ("nothing loops", only transform/opacity animate, reduce-motion lands on the final frame) are contradicted by shipped code. | Not in digest | Open: backlog 7 |
| DOC-12 | Medium | The Scales table is wrong and incomplete (a spacing step of 20 that does not exist, 2 of 9 motion durations, 5 of 11 text styles). | Not in digest | Open: backlog 7 |
| DOC-13 | Low | Rule 1 places hex literals in app_colors.dart, section 1 says lib/core/theme/, and the test enforces the looser version. | Not in digest | Open: backlog 7 |
| DOC-14 | Medium | The token semantics table is incomplete: warnings are assigned to negative but caution is drawn in brand, and positive/negative double as Buy/Sell. | Not in digest | Open: backlog 7 |
| DOC-15 | Medium | The JSX visual reference contradicts the doc and the app (it draws the condemned "Margin level" ring and a fifth "Assistant" nav item). | Not in digest | Open: backlog 7 |
| DOC-16 | Medium | As a design-system spec the doc lacks a component inventory, a state matrix, type-ramp usage, accessibility requirements and checklists. | Not in digest | Open: backlog 4 |
| UXT-15 | Medium | The Execution section of DESIGN_SYSTEM.md no longer describes the shipped ticket. | Not in digest | Open: backlog 7 |
| UXP-9 | Medium | The design system specifies a deterministic on-device Assistant, but the shipped one is a bridge-side LLM, and the UI under-discloses it. | Not in digest | Open: backlog 7 |
| RDM-3 | Medium | Nothing ties the docs to the code: five generations of test baselines, three of "current" versions, and no workflow runs on a docs change. | Not in digest | Open: backlog 7 |
| RDM-4 | Medium | Items already planned in the roadmap are still open. | Not in digest | Open: backlog 7 |
| RDM-5 | Medium | The design source of truth still describes the Assistant as deterministic, on-device and LLM-free. | Not in digest | Open: backlog 7 |
| RDM-6 | Medium | Status lines contradict the code and each other ("Nothing in this plan is started", "not started" on a shipped feature, duplicate phase numbers). | Not in digest | Open: backlog 7 |
| RDM-7 | Medium | The newest feature (Zones "Remove zone") bypassed the destructive-control rule and its README audit table, and nothing enforces either. | Not in digest | Open: backlog 4 |
| RDM-8 | Medium | DESIGN_SYSTEM.md scale tables and rule 1 have drifted from the token code. | Not in digest | Open: backlog 7 |
| RDM-9 | Medium | "New look" ships as a Settings switch with its own widget family, but no design document mentions it. | Not in digest | Open: backlog 7 |
| RDM-10 | Medium | Navigation is described five different ways, and Settings copy still sends the trader to an "Activity tab" that the bar calls Analytics. | Not in digest | Open: backlog 7 |
| RDM-11 | Medium | Design-system rules with no machine check have already slipped: a direct HapticFeedback call, a waived flag-per-block rule and hard-coded help ids. | Not in digest | Partly fixed (Tranche 1): raw haptics now at 0 and ratcheted; flag-per-block and help-id rules remain, backlog 7 |
| RDM-12 | Medium | There is no consolidated UI contribution checklist. | Not in digest | Open: backlog 7 |
| RDM-14 | Medium | android_app/README.md (82 KB) still documents superseded order-ticket, accounts and structure behaviour next to the current one. | Not in digest | Open: backlog 7 |
| RDM-15 | Medium | There is no docs index, archive, changelog or decision log: 750 KB in 23 Markdown files, with five implemented plans beside live ones. | Not in digest | Open: backlog 7 |
| RDM-16 | Low | Workflows, the design reference and the parity test contain small stale statements. | Not in digest | Open: backlog 7 |

## 11. Screens, navigation and settings

These findings from the core and peripheral screen reviews do not fit the ten areas above.

| ID | Severity | Finding | Evidence | Status |
|---|---|---|---|---|
| UXC-9 | Medium | The Positions filter bar packs nine controls into one non-wrapping row, and sorting hides the losers. | Not in digest | Open: backlog 4 |
| UXC-11 | Medium | Dashboard defaults contradict "essentials only": Live monitor, Quick trade and Bank partial are on by default, and Automation is last. | Not in digest | Open: backlog 4 |
| UXC-12 | Medium | Navigation has gaps: no back handling, Market reachable only by swiping and never highlighted, and alert notifications not routed. | Not in digest | Open: backlog 4 |
| UXC-13 | Medium | The Customize editor has dead and unsafe controls: size does nothing for three headline blocks, and Reset is instant with no undo. | Not in digest | Open: backlog 4 |
| UXC-15 | Low | Hand-opened positions have five names and Scale Out three, and EA input names and wire tokens appear in trader copy. | Not in digest | Open: backlog 4 |
| UXP-7 | High | Flag hygiene is unchecked: one switch does nothing, Profit Cycle has no switch, and hints point at switches that do not exist. | Not in digest | Open: backlog 7 |
| UXP-8 | High | Notifications have no tap-through, alerts never check permission, and session reminders are not re-armed at launch. | Not in digest | Open: backlog 2 |
| UXP-10 | Medium | Settings search runs on hand-written keyword strings and cannot find six of nine EA sections by their own titles. | Not in digest | Open: backlog 7 |
| UXP-11 | Medium | One Settings scroll holds everything, and the EA card mixes nine tools, three row idioms and two persistence rules. | Not in digest | Open: backlog 4 |
| UXP-12 | Medium | Explanatory copy lives in four places and has drifted, and Help and What's new are thin and hard to reach. | Not in digest | Open: backlog 7 |
| UXP-13 | Medium | First run is a developer form with two dead ends and an unguarded insecure-certificate switch. | Not in digest | Open: backlog 4 |
| UXP-16 | Low | Market is a fifth page with no navigation item, and the swipe order differs from the bar order. | Not in digest | Open: backlog 4 |

## Found while implementing Tranche 1

1. `ScaleInSheet.dispose` called `ref.read`, which Riverpod forbids, so closing the sheet threw an error. Fixed by capturing the notifier in `initState`.
2. On a 412 px-wide phone, the all-looks sweep found bottom navigation labels wrapping to two lines and overflowing the fixed-height bar. It also found the Chronograph nav item overflowing at 1.3x text. Fixed: labels stay on one line, are scaled to fit, and use `Flexible`.
3. The first version of the lock gate kept showing its loading spinner, because `Overlay` reads `initialEntries` only once. Fixed before landing.
4. On this machine `HTTP_PROXY` is set without `NO_PROXY`. Every `flutter test` failed to load until `NO_PROXY=localhost,127.0.0.1` was set.

## Not reviewed in depth

From the plan's list of the critic's gaps:

- The native Android shell: splash, system bars and notification icon.
- Crash and error UX. There is no global error handler.
- The TradingView screen. The trader can change the symbol inside the WebView while the order overlay keeps the original symbol.
- QR pairing.
- Start-up cost.

The critic also noted:

- Demo mode is a three-frame stub.
- There is no display-formatting layer.
- There is no end-to-end or on-device smoke test.
- Nothing captures evidence from real use.

## Owner decisions needed

- Does the classic look survive? The `DESIGN_SYSTEM.md` rewrite and the "New look" clean-up (CMP-5, DOC-2) wait on this.
- Is one-tap BUY/SELL intended on LIVE accounts?
- Where must PANIC be visible (UXC-8, DOC-8)?
- Should the committed release keystore be rotated (TST-2, AUT-8)?

## How to re-check

- `python scripts/check_wiring.py --all`
- `python android_app/tool/ui_scan.py`
- `flutter test test/all_looks_sweep_test.dart` (from `android_app/`)
- Full `flutter test` (from `android_app/`)
