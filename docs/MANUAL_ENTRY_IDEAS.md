# Manual entries — research and idea backlog

> **Status: RESEARCH ONLY. Nothing here is implemented, and no code was changed to produce it.**
> This file is a backlog of candidate work on the *manual entry* path — the trader deciding, by
> hand, to open a position — grounded in a read of the current `android_app/`, `vps_bridge/` and
> `mt5_ea/` sources at `claude/trade-manager-ecosystem-ydk7np`. Line/behaviour references were
> accurate when written; re-confirm before implementing any one of them.
>
> Docs-only change, so no component version constant moves (`CLAUDE.md`'s versioning rule applies
> to a component you actually change). Whichever idea is picked up later bumps the constants for
> the tiers it touches, in that commit.

---

## 1. What "manual entry" is in this system today

Three surfaces can open a position by hand. They are not variations on one engine — they produce
different wire messages and have different capabilities.

| Surface | File | Produces | Notes |
|---|---|---|---|
| **Command Bar ticket** (Execution tab → Manual) | `android_app/lib/features/execution/screens/command_bar_screen.dart` (~1.7k lines) | `EXECUTE_ORDER` | The real order ticket: symbol, side, trade style, named SL/TP presets, risk%/lots sizer, live risk preview, comment, broadcast switch |
| **Chart order overlay + floating trade bar** | `android_app/lib/features/activity/widgets/chart_order_overlay.dart`, `floating_trade_bar.dart` | `EXECUTE_ORDER` *or* `DEPLOY_STRATEGY_X` | Draggable SL/TP lines for a market order; draggable range lines for a grid |
| **Text mode** (Execution tab → Text) | `android_app/lib/features/execution/widgets/trade_text_form.dart`, `vps_bridge/src/tradeText/` | `DEPLOY_STRATEGY_X` only | Explicitly *not* a manual-entry path — `docs/TEXT_TO_TRADES_PLAN.md` documents why a sentence cannot become an `EXECUTE_ORDER` (mandatory absolute-price SL) |

### What the wire can express today

`vps_bridge/src/schemas/executeOrder.schema.ts` is the whole manual-entry vocabulary:

```
orderId (req) · symbol (req) · side BUY|SELL (req) · volume (req, ALWAYS literal lots)
stopLoss (req, absolute price) · takeProfit · comment · price (advisory, slippage guard only)
```

`additionalProperties: false`, so anything not in that list is unrepresentable until the schema
changes. Notably absent: **order type** (everything is a market order), **entry price**,
**expiry**, **magic/tag**, **deviation/slippage tolerance**, **fill policy**, and any attached
management rule.

### What the EA does with it

`mt5_ea/BridgeEA.mq5:2541` `HandleExecuteOrder` → `OpenTrancheGroup` (`:2599`) → `req.action =
TRADE_ACTION_DEAL` (`:2699`). Market execution only, split into tranches, capped by
`InpMaxLotCap` (`:236`). The EA *does* already know the pending-order universe —
`ORDER_TYPE_BUY_LIMIT` … `ORDER_TYPE_SELL_STOP_LIMIT` are all named in its order-type formatter
(`:4438-4443`) and `TRADE_ACTION_PENDING` is used by `StrategyXGrid.mqh:894` and
`StrategyAveragingLadder.mqh:568` — but **no manual-entry path reaches it**. `CANCEL_PENDINGS`
exists as a command; nothing in the app can *create* a pending order.

### Gaps this backlog is built around

1. **No pending orders at all from a manual ticket.** Limit/stop entries — the most ordinary
   discretionary tool there is — are unreachable.
2. **Every stop is a fixed pip distance.** No ATR, no structure, no cash-based stop, even though
   the EA already computes ATR and a full MTF structure map with entry/stop/target levels.
3. **Sizing is risk-% or literal lots, nothing else.** No fixed-cash risk, no R units, no
   per-day budget.
4. **Nothing is attached to the order at submit time.** `MODIFY_SL_TP`, `SET_TP_LADDER`,
   `SET_SYMBOL_BREAKEVEN_LOCK`, `SET_RUNNER_ISOLATION` all exist — as *separate* post-entry
   commands the trader must fire by hand afterwards.
5. **Rich context is computed and then not used at the moment of entry** — `MARKET_REGIME`,
   `MTF_STRUCTURE`, news (`GET_NEWS`, `newsPoller.ts`), sessions (`session_clock.dart`),
   exposure (`analysis/symbolExposure.ts`), the trade journal (`persistence/tradeJournal.ts`).
6. **Failure modes end at a spinner.** An in-flight order with no `TRADE_UPDATE` has no timeout,
   and there is no reconciliation after a reconnect.

---

## 2. Invariants any idea here must respect

These are not preferences; they are load-bearing and each has a documented cause.

- **A stop loss is mandatory at three layers** (bridge schema, EA rejection, app validation). No
  idea may produce a stop-less order, including "pending order with SL added on fill".
- **`EXECUTE_ORDER.volume` is always literal lots, never risk-percent** (`BridgeEA.mq5:118-125`
  records the real bug where "1 lot" was read as 1% of balance and split into oversized
  positions). Any new sizing mode resolves to lots **client-side**, before the payload is built.
- **Wire-first order of work** (`CLAUDE.md`): schema → `validator.ts` → Dart model → MQL5 parser.
  A field that lands in one tier and not the others is the failure mode the `wire-command` skill
  exists to prevent.
- **Guards fail open, capability gates fail closed.** Risk guards (`risk/*.ts`) let a trade
  through when a reading is unknown; `marginMode`-style capability checks hide the control when
  unknown (`schemas/types.ts` documents both stances). New work picks the matching one
  deliberately.
- **Presets change *where*, never *how much*.** `NamedPreset` carries no size on purpose
  (`execution_preset.dart`) — applying one must not be able to resize a position about to fire.
- **Advisory stays advisory.** `MTF_STRUCTURE` is explicitly "a number for the trader's own
  judgment, not an order" (`mtf_structure.dart`). Prefilling a ticket from it is fine; firing
  from it is not.
- **Every new surface gets a feature flag** in `feature_flag_catalog.dart`, and anything sharp
  ships **off** (the Rescue Hedge / Profit Cycle precedent).
- **Risk is advisory in the ticket, never a dead button.** `command_bar_screen.dart`'s header
  records the bug where a fixed 3-pip spread threshold silently disabled BUY/SELL on gold. Only
  "not connected / stale / no price / inverted SL-TP" may block.
- **Trader-facing strings use display names**, wire tokens stay on the wire
  (`core/utils/wire_labels.dart`).

---

## 3. The ideas

Format: **effort** S (a day or less, single tier) / M (multi-day, two tiers) / L (all three tiers
or a new wire message with EA execution logic). **Tiers** names what must change.

### A. Order types the wire cannot express today

**1. `PLACE_PENDING` — limit and stop entries.**
A new command carrying `orderType` (`BUY_LIMIT|SELL_LIMIT|BUY_STOP|SELL_STOP`), `entryPrice`,
plus the existing volume/SL/TP fields. EA handler builds `TRADE_ACTION_PENDING` the way
`StrategyXGrid.mqh:894` already does, under the same magic number so `CANCEL_PENDINGS` and
`BasketManager`'s existing pending-aware exposure maths (`BasketManager.mqh:1591`) pick it up for
free. The single highest-value gap in this document.
*Tiers: bridge + EA + app · New schema · Effort L*

**2. Pending expiry.**
`expiry` on that schema — GTC, end of day, or an explicit timestamp (`ORDER_TIME_SPECIFIED`).
Without it a forgotten limit fires into a market that moved on days ago.
*Tiers: bridge + EA + app · Field on #1 · Effort S once #1 lands*

**3. Stop-limit entries.**
`BUY_STOP_LIMIT`/`SELL_STOP_LIMIT` need a trigger price *and* a limit price. The EA's formatter
already names them (`BridgeEA.mq5:4442-4443`). Worth doing as a follow-on to #1, not inside it —
the two-price UI is its own design problem.
*Tiers: bridge + EA + app · Effort M*

**4. Pending order list, modify-one, cancel-one.**
Today's only pending control is `CANCEL_PENDINGS` — *all of them*, magic-scoped, no way to see
what exists. Needs a `PENDING_ORDERS` broadcast (EA→app) plus `MODIFY_PENDING`/`CANCEL_PENDING`
keyed by ticket. A prerequisite for #1 being usable rather than fire-and-forget.
*Tiers: bridge + EA + app · Effort L*

**5. OCO brackets.**
Two pendings where a fill on one cancels the other. Needs an EA-side link table (keyed by a
shared bracket id in the order comment or magic) checked in `OnTradeTransaction`. The
"blackout" failure — both fill in a fast market — must be designed for, not assumed away.
*Tiers: bridge + EA + app · Effort L*

**6. Breakout bracket.**
The specific, common case of #5: buy-stop above a range high, sell-stop below the low, one
cancels the other. Worth a dedicated form because the inputs are "the range" plus one risk
number, not two independent tickets.
*Tiers: app (on #5) · Effort M*

**7. Retrace ladder from one ticket.**
2–4 limit legs into a pullback sharing one stop and one total risk figure. Deliberately *not*
Strategy X: that has its own recentre/cycle/trail semantics and `totalRiskPercent` on the wire.
This is "my one entry, staged", and it should say so.
*Tiers: bridge + EA + app · Effort L*

**8. Alert-armed entry.**
`AlertRule` already supports `priceCross`, `trendFlip`, `percentMove`, `pnlThreshold`, evaluated
edge-triggered on-device (`alert_evaluator.dart`). Let a rule carry an armed ticket that fires on
trigger. This is the *app* opening a position without a human present, so it needs: explicit
arming, a visible armed-orders list, an expiry, a re-validation of price/spread at fire time, and
its own feature flag shipped off.
*Tiers: app (+ bridge guard) · Effort M · **Highest care-required item in this list***

**9. Time-triggered entry.**
"Send this at the London open." `session_clock.dart` already resolves session boundaries through
IANA zones with per-instant DST. Same arming/expiry/re-validation requirements as #8.
*Tiers: app · Effort M*

### B. Position sizing

**10. Fixed-cash risk mode.**
A third `SizeMode` beside `riskPercent`/`lots`: "risk $200". Converts to lots client-side through
the existing `RiskCalculator.calculateLotSize`. Most traders think in cash, not percent, once the
account is a fixed size.
*Tiers: app only · Effort S*

**11. Notional / margin sizing mode.**
"Open $50k of exposure" or "use 20% of free margin". `contractSize` is already in
`SymbolInfoPayload` and `marginFree` already arrives on `ACCOUNT_INFO`.
*Tiers: app only · Effort S*

**12. R-unit quick chips.**
Define one R per account (cash or %), then size by 0.5R / 1R / 2R chips. Makes every other
R-based idea in this document (#21, #23, #60) speak one language.
*Tiers: app only · Effort S*

**13. Make the drawdown cap visible.**
`capLotsToRemainingDrawdown` (`risk_calculator.dart`) already silently trims a position to fit
the remaining drawdown budget. The ticket should show the budget as a bar and say "trimmed 0.42
→ 0.19 lots" — a silent trim is exactly the kind of surprise the rest of this codebase writes
paragraphs to avoid.
*Tiers: app only · Effort S · Fixes a real present-day rough edge*

**14. Per-day and per-symbol risk budgets.**
"No more than 3% of equity at risk in manual entries today", counted across fired tickets. Device
-local is the cheap version; bridge-side (journal-backed) is the honest one, since it survives a
reinstall and covers every client.
*Tiers: app, or bridge + app · Effort M*

**15. Correlation-aware sizing warning.**
`analysis/symbolExposure.ts` already computes per-currency exposure. Before firing a fourth USD
short, say so: "this makes you −4.1 lots USD across 4 symbols". Advisory, never blocking.
*Tiers: app (bridge data exists) · Effort M*

**16. Explain the broker clamp.**
`RiskCalculationResult` already returns `isBelowBrokerMinimum`/`isAboveBrokerMaximum` — the
ticket should surface what the clamp did to the *actual* risk taken ("min lot 0.01 = 2.4% risk,
not the 1% you asked for"), which is the case where a small account silently over-risks.
*Tiers: app only · Effort S*

**17. Equity vs. balance sizing, stated.**
`_submit` uses `state.equity ?? state.balance` without saying which. With positions open those
differ materially. Show the basis, and let the trader choose it.
*Tiers: app only · Effort S*

**18. Per-tranche preview in the ticket.**
The EA splits into tranches (`OpenTrancheGroup`) and a `show_detailed_tranche_preview` flag
exists — the ticket should show the split it will actually produce (including where
`InpMaxLotCap` truncates), not just a single lot number.
*Tiers: app (needs EA cap visibility) · Effort M*

### C. Stops and targets

**19. ATR-based stop presets.**
"1.5 × ATR(14) on M15" instead of a fixed pip count. The EA already computes ATR for the regime
engine and the grid presets; exposing the current value per symbol turns every preset from a
guess into a measurement.
*Tiers: EA (broadcast ATR) + app · Effort M*

**20. Structure-snapped stops.**
`MTF_STRUCTURE` carries swing ranges, session extremes and POIs. Offer "put my stop below the
last swing low + buffer" as a one-tap alternative to a typed distance. Advisory prefill only.
*Tiers: app only (data exists) · Effort M*

**21. R-multiple take profits.**
Express TP as "2R" and let it recompute whenever the SL moves, instead of a second independent
pip box that silently goes stale when the stop changes.
*Tiers: app only · Effort S*

**22. TP ladder at entry.**
`SET_TP_LADDER` exists as a post-entry command. Let the ticket define the ladder up front so the
trade is fully specified at the moment of the decision, not after it.
*Tiers: app (+ sequencing on ACK) · Effort M*

**23. Attach a breakeven rule at submit.**
"Move to BE at +1R." `SET_SYMBOL_BREAKEVEN_LOCK` already exists; the gap is binding it to *this*
order at fire time rather than remembering to arm it afterwards.
*Tiers: app (+ bridge sequencing) · Effort M*

**24. Trailing choice at entry.**
The EA has trailing machinery (Chandelier, the grid trail arm/give-back pair). Manual entries
can't select any of it. A "trail: off / fixed N pips / Chandelier" selector on the ticket.
*Tiers: EA + bridge + app · Effort L*

**25. Spread-aware stop padding.**
Opt-in: add the live spread plus a buffer to the stop distance, so a 5-pip scalp stop on a
3.2-pip-spread gold isn't placed inside the spread. `describeExecutionRisk` already *detects*
this case and warns; padding is the fix it doesn't offer.
*Tiers: app only · Effort S*

**26. Stops-level pre-check.**
Add `stopsLevel`/`freezeLevel` to `SymbolInfoPayload` so the app can say "your broker requires at
least 12 points" *before* the broker rejects the order. Today that rejection round-trips through
the EA to become an opaque retcode.
*Tiers: EA + bridge + app · Effort M*

**27. Cash-anchored stop.**
"Stop me out at −$150" → solve for the SL distance given the lots (the inverse of today's
distance → lots). The two halves of the same triangle; the ticket only offers one direction.
*Tiers: app only · Effort S*

### D. Speed and ergonomics

**28. Repeat last entry.**
One tap to re-fire the previous manual ticket (same symbol/side/size/SL), with the SL recomputed
against the current price. The single most common thing a discretionary scalper does twice.
*Tiers: app only · Effort S*

**29. Full ticket presets.**
Today's `NamedPreset` is SL/TP only, deliberately. A *separate*, explicitly-labelled "full setup"
preset that also carries size would be genuinely useful — but it must announce the resize it
performs, because the no-size rule exists to stop a preset tap silently changing money at risk.
*Tiers: app only · Effort M · Read `execution_preset.dart`'s doc comment before touching this*

**30. Opt-in per-symbol defaults.**
Prefs are global on purpose (the per-symbol version raced its own async load and overwrote real
presets). A per-symbol *override* is still wanted — implemented with the load-transition pattern
`ExecutionPresetRepository` documents, not the one that broke.
*Tiers: app only · Effort M*

**31. Hold-to-fire for large risk.**
Above a threshold (say 2%), the button requires a press-and-hold rather than a modal. Keeps the
fast path fast and makes the dangerous path physically deliberate.
*Tiers: app only · Effort S*

**32. Stepper keypad for SL/TP/size.**
A thumb-reachable sheet with ± steppers at the symbol's own pip granularity. Typing four digits
into a small field with one hand on a moving market is the worst part of the current ticket.
*Tiers: app only · Effort S*

**33. Chart-axis swipe to fire.**
Swipe up on the price axis to buy, down to sell, at the current ticket settings. Pairs with #31
for the confirmation model.
*Tiers: app only · Effort M*

**34. Flip the ticket.**
One tap mirrors side, SL and TP to the opposite direction. `_PipsAndPriceField` already handles
the side-aware price maths, so this is mostly wiring.
*Tiers: app only · Effort S*

**35. Recent/watchlist symbol switcher.**
The current picker is a full modal sheet listing the whole catalogue. A row of recent symbols
plus the existing watchlist (`watchlist_repository.dart`) is one tap instead of three.
*Tiers: app only · Effort S*

**36. Home-screen / notification quick fire.**
An Android widget or notification action that fires a pre-armed ticket. Same arming and expiry
requirements as #8 — an order that leaves the phone without the app open needs all of them.
*Tiers: app only · Effort M*

### E. Chart-driven entry

**37. Draggable entry line.**
The overlay drags SL and TP but has no entry line, because everything is a market order. Once #1
exists, the entry line is what makes limit orders feel native on a phone.
*Tiers: app (on #1) · Effort M*

**38. Snap-to-level dragging.**
Magnetise the dragged lines to structure POIs, session high/low and round numbers, with a visible
snap indicator. `draggable_chart_line.dart` already throttles drag commits, so the snap belongs
in the same commit path.
*Tiers: app only · Effort M*

**39. Risk box, not two lines.**
Shade the entry→SL and entry→TP regions and label them with $ and R. The floating bar already
computes `cashAtRisk`, `lotSize` and `riskReward`; this puts those numbers where the eye is.
*Tiers: app only · Effort S*

**40. Long-press to compose.**
Long-press a chart price → "sell limit here, SL 20 pips above, 1% risk" as a filled draft ready
to fire. Turns a level you spotted into a ticket without leaving the chart.
*Tiers: app (on #1) · Effort M*

**41. Measure tool.**
Drag any two prices and read distance in pips, cash at the current risk setting, and the lots it
implies. Useful before a ticket exists at all.
*Tiers: app only · Effort S*

**42. Persist the chart draft per symbol.**
`ChartOrderDraft` is lost on tab switch. Keeping it per symbol means a half-composed idea
survives a glance at Positions.
*Tiers: app only · Effort S*

**43. Stop-hit replay.**
"This 12-pip stop would have been hit 7 times in the last 200 M5 bars." Needs historical bars in
the app (a real cost — the app has ticks, not bars), so treat this as a large item or a
bridge-computed statistic rather than a chart feature.
*Tiers: EA/bridge + app · Effort L*

### F. Pre-trade context

**44. News blackout guard.**
`news/newsPoller.ts` and `GET_NEWS` already exist. Warn — and optionally require a hold-to-confirm
— when a manual entry lands within N minutes of a high-impact event for that symbol's currencies.
Advisory by default, per the "never a dead button" rule.
*Tiers: app (+ bridge severity data) · Effort M*

**45. Session-aware warnings.**
"Tokyo closes in 8 minutes" on a scalp ticket; "you're entering the London/NY overlap" on a
range fade. `session_clock.dart` computes all of this already and nothing on the ticket consumes
it.
*Tiers: app only · Effort S*

**46. Spread history sparkline.**
Is 3.2 pips wide for *this* symbol at *this* hour, or normal? The ticket shows a live spread with
no baseline, and `describeExecutionRisk`'s 3-pip default is a constant standing in for exactly
this missing measurement.
*Tiers: EA/bridge (rolling stats) + app · Effort M*

**47. Carry cost disclosure.**
Swap per lot per night, and the triple-swap day, shown when the trade style is Position. A swing
entry on a negative-carry pair is a different trade than its chart says.
*Tiers: EA (`SYMBOL_SWAP_LONG/SHORT`) + bridge + app · Effort M*

**48. Regime badge inside the ticket.**
`MARKET_REGIME` is broadcast and already gates grid deploys. On a manual ticket it should be
visible and honest: "regime says DOWN — this is a counter-trend buy". Advisory, and explicitly
*not* a block: the whole point of a manual entry is that the trader has a reason.
*Tiers: app only · Effort S*

**49. One-tap prefill from the structure bias.**
`MtfStructureMap.directionalBias` already carries direction, confidence and ATR-multiple
entry/stop/target levels, and its own doc comment says plainly that it is a trade idea. Let the
trader load it into the ticket in one tap — and still be the one who fires it.
*Tiers: app only · Effort S · Highest value-per-line in this section*

**50. Exposure preview before firing.**
"After this: +3.2 lots long USD, 62% of it in one correlated cluster." Same data as #15, shown at
the moment of decision rather than as a warning.
*Tiers: app only · Effort M*

### G. Safety rails

**51. Risk-tiered confirmation.**
Silent under 0.5%, a confirm sheet to 2%, PIN or biometric above that — reusing
`app_lock_service.dart`. Beats one fixed confirmation dialog that traders learn to tap through.
*Tiers: app only · Effort S*

**52. Cooling-off after consecutive losses.**
After N losing manual entries in a row, an opt-in soft pause with an explicit override. Must be
visibly distinct from the EA's hard safety lockout — conflating a self-imposed pause with a
kill-switch breach would be a serious UI lie.
*Tiers: app (journal-aware) · Effort M*

**53. Duplicate-order guard.**
Same symbol/side/size inside a few seconds is almost always a double-tap or a retry, not two
trades. Belongs in the app *and* the bridge (the bridge already has `nonceCache.ts` for replay
protection — a different problem, similar shape).
*Tiers: app + bridge · Effort S*

**54. Per-symbol concurrent position ceiling.**
"No more than 3 open manual entries on XAUUSD." Cheap, and it catches the revenge-add pattern.
*Tiers: app or bridge · Effort S*

**55. Bridge-side manual-entry limits.**
A per-account rate limit and daily realized-loss ceiling on `EXECUTE_ORDER`, built on the
`risk/overridableGuards.ts` pattern. Server-side is the version that still holds when the phone
is reinstalled or a second client connects.
*Tiers: bridge only · Effort M*

**56. Explain the lockout in the ticket.**
When `safetyLockoutActiveProvider` is true the banner shows, but the ticket still lets the trader
compose and fire an order the EA will reject. Say why, in the ticket, before the tap.
*Tiers: app only · Effort S · Fixes a real present-day rough edge*

### H. Feedback and journal

**57. Fill-quality report.**
The `price` field is already sent as the client's observed price at submit. Comparing it to the
fill in `TRADE_UPDATE` gives slippage in pips *and* cash, per entry — the number that tells a
scalper whether their edge survives their broker.
*Tiers: app only (data exists) · Effort S*

**58. Setup tagging.**
A structured tag in `comment` ("london-open-fade"), chosen from the trader's own list. Costs one
optional field's worth of discipline and unlocks #60 entirely.
*Tiers: app (+ journal indexing) · Effort S*

**59. Pre-trade note.**
One line of "why I'm taking this", captured at submit and stored with the journal entry. The
cheapest possible trading journal, and it only works if it's captured *before* the outcome is
known.
*Tiers: app + bridge (`tradeJournal.ts`) · Effort M*

**60. Per-setup expectancy.**
`GET_TRADE_HISTORY` already exists. Win rate, average R, and expectancy grouped by the tag from
#58 — "your london-open-fade is 8R over 22 trades; your revenge adds are −11R".
*Tiers: app (+ bridge aggregation) · Effort M*

**61. Latency budget, shown.**
`formatExecutionLatencyBadge` reports per-fill latency. A rolling p50/p95 on the ticket tells the
trader what a market order *currently* costs — which is the thing that decides whether a 5-pip
scalp is viable at all right now.
*Tiers: app only · Effort S*

**62. Plain-language rejections.**
Map broker retcodes and guard codes to sentences. `wire_labels.dart` already does this for some
ACKs; the gap is the rejection path, which is exactly where an opaque code costs the most.
*Tiers: app (+ bridge/EA code passthrough) · Effort M*

### I. Multi-account and batch

**63. Per-account overrides on broadcast.**
Broadcast currently has every EA recompute from its own balance — the right default. An explicit
per-account multiplier (0×, 0.5×, 2×) would let one account sit out or lead, without abandoning
that default.
*Tiers: bridge + app · Effort M*

**64. Manual basket entry.**
One ticket, N symbols, equal risk each, one confirmation. Text mode proves the batch-confirm
pattern for grids; manual entries have no form path to it.
*Tiers: app only · Effort M*

**65. Dry-run mode.**
Run the whole pipeline — sizing, guards, signing, bridge validation — and stop before the EA,
journaling what *would* have been sent. The only honest way to rehearse a ticket change without
a demo account, and directly useful for verifying any idea in this document.
*Tiers: bridge + app · Effort M*

### J. Reliability of the entry path

**66. Composed-offline expiry.**
A ticket composed while disconnected and fired on reconnect is priced against a dead quote.
Either refuse it or re-price it, with the age stated: "composed 4 minutes ago".
*Tiers: app only · Effort S*

**67. Idempotent retries.**
Reuse `orderId` on a retry and have the EA keep a short seen-id cache, so a retry after an
ambiguous timeout cannot open a second position. Today a retry is simply a new order.
*Tiers: EA + app · Effort M*

**68. In-flight timeout with a definite verdict.**
`_pendingOrderId` waits indefinitely for a `TRADE_UPDATE`. After N seconds it should say
"unknown — check MT5" rather than spin, because "unknown" is the true state and the trader needs
to act on it.
*Tiers: app only · Effort S · Fixes a real present-day rough edge*

**69. Reconnect reconciliation.**
After a dropped socket, ask what opened during the gap and show it before allowing another manual
entry — the alternative is doubling a position you already have.
*Tiers: EA/bridge + app · Effort M*

**70. Tick freshness, in seconds.**
`telemetryStale` is a boolean. "Last tick 8s ago" lets the trader judge; a binary flag makes the
app judge for them, and it's wrong at exactly the quiet-market moments where it matters.
*Tiers: app only · Effort S*

---

## 4. If only a handful get built

Ranked by value per unit of risk, given the invariants in §2:

1. **#1 `PLACE_PENDING`** — the one structural gap. Everything in §E and several of §A depend on
   it, and the EA already has the machinery.
2. **#13, #56, #68** — three present-day rough edges (a silent lot trim, a ticket that composes
   orders the EA will reject, a spinner with no terminal state). Each is app-only, small, and
   makes existing behaviour honest rather than adding surface.
3. **#49 structure prefill** and **#48 regime badge** — data already on the device, already
   computed, currently invisible at the one moment it matters. No wire change.
4. **#10 / #12 sizing modes** — small, app-only, and they make the ticket speak the language
   traders actually use.
5. **#57 fill quality + #61 latency** — turns data already arriving into the feedback loop that
   tells the trader whether manual scalping is viable on this broker at all.

Deliberately **not** in that list: #8 and #9 (the app firing orders unattended), #24 and #43
(three-tier changes with EA execution logic), #29 (fights a deliberate design decision). All are
worth doing eventually; none should be the first thing built.

## 5. Checklist for whichever one is picked

1. Invoke the `wire-command` skill if the idea touches the protocol at all.
2. Schema in `vps_bridge/src/schemas/` → register in `validator.ts` → `MessageType` in
   `types.ts` → Dart model in `android_app/lib/core/models/` → MQL5 parse + execute in
   `BridgeEA.mq5`. In that order.
3. Tests: Dart tests under `android_app/test/` (119 test files today), bridge tests beside the
   source (53 today). Trading-maths changes need a pure-function test, not a widget test.
4. MQL5 changes must pass `mt5_ea/scripts/deskcheck.py` — there is no compiler in CI.
5. Feature flag in `feature_flag_catalog.dart`; anything sharp ships off.
6. Bump the version constant for **every** tier touched, in the same commit: `vps_bridge/
   package.json` + `src/config.ts` (`BRIDGE_VERSION`, currently `0.13.0`), `BridgeEA.mq5`
   `#property version` (currently `2.13`), `android_app/pubspec.yaml` (currently `1.20.0+25`).
