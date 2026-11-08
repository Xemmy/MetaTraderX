# Per-pair averages, breakeven auto-close, price/trend alerts, and a usability pass

> **Status board.** Update this as phases land, so the work can be picked up cold.
>
> | Phase | State | Commit |
> |---|---|---|
> | 1 — Gate the PANIC button | **done** | `cf66f4c` |
> | 2 — Per-pair weighted average entry, both sides | **done** | `61d1150` |
> | 3 — Per-symbol breakeven auto-close | **done** | `c047571` |
> | 4 — Price and trend alerts | **done** | `df96327` |
> | 5 — Plain-language feedback | **done** | `fde3fc6` |
> | 6 — Manual reconnect | **done** | `c0d1e06` |
> | 7 — Split and scale the Positions tab | **done** | `29c4769` |
> | 8 — Design tokens and dual theme | **done** | `71fcbf0` |
> | 9 — Chart primitives and equity history | **done** | `102d5e9` |
> | 10 — Nav shell: bottom bar and centre FAB | **done** | `bf82517` |
> | 11 — Execution tab reorganisation | **done** | `3247137` |
> | 12 — Shared atoms and colour-literal sweep | **done** | `384d1f5` |
> | 13 — Dashboard: hero, rings, exposure, nudge | **done** | `00803f9` |
> | 13b — Analytics redesign | **done** | `20311fd` |
> | 14 — AI Assistant screen | **done** | `6f663af` |
> | 15 — Design docs and React reference | **done** | `44e2a86` |
> | Review — bug sweep across Phases 1–15 | **done** | see below |
> | 16 — Real LLM-backed AI Assistant | **done** | `c541943` |
> | 17 — Rescue Hedge on app-opened tranche positions | **done** | `5731ad6` |
> | 18 — Live prices for every symbol the app needs | **done** | `699ba86` |
> | 19 — Fix EXECUTE_ORDER.volume risk-%/lots misread (money-safety) | **done** | see below |
> | 20 — Total SL/TP exposure per position group (open vs. open+pending) | **done** | see below |
> | 21 — Grid Breakeven Lock + a real trailing-stop off switch | **done** | see below |
> | 22 — Raise grid-levels ceiling to 500 (widen magic-number encoding) | **done** | see below |
> | 23 — Make "Breakeven auto-close" honest: name, threshold, arm state | **done** | see below |
> | 24 — Track the EA's live drawdown ceiling on the risk budget, not a static setting | **done** | see below |
> | 25 — Enforced MQL5 desk-check in CI (see `docs/MQL5_DESKCHECK_PLAN.md`) | **done** | see below |
> | 26a — Feel: haptics vocabulary and live P&L flash (app) | **done** | see below |
> | 26b — Steady shell: fade-through tabs, state that survives a tab switch, connection banner, readable toasts (app) | **done** | see below |
> | 26c — Sure ticket: one order per tap, SL/TP boxes send only what they show, honest Indicative (app) | **done** | see below |
>
> Branch: `claude/trade-manager-ecosystem-ydk7np`. Green baseline to hold or
> beat: **884 Flutter tests, 481 bridge tests**, `flutter analyze` clean,
> `tsc --noEmit` clean. `flutter` is not on PATH — use
> `/root/flutter-sdk/flutter/bin`. MQL5 has no compiler here; run
> `python3 mt5_ea/scripts/deskcheck.py mt5_ea/*.mqh mt5_ea/*.mq5` instead — it
> now runs clean (see Phase 25) and gates CI on `mt5_ea/**` changes via
> `.github/workflows/mt5-ea-ci.yml`.
>
> **The review pass, and what it found.** A read of every phase against a
> green suite (854 Flutter / 444 bridge at the time) turned up seven defects
> that the tests could not have caught, four of them because a test actively
> pinned the wrong behaviour. Each fix below carries a regression test that
> was confirmed to fail against the pre-fix code:
>
> 1. **The assistant printed negative drawdown headroom.**
>    `assistant_answers.dart` recomputed `max - used` locally instead of
>    reading `remainingDrawdownPercent`, which `strategyRecommender.ts:195`
>    already clamps at zero. Past the ceiling it read "leaving -3.2% of
>    headroom". Reachable in normal operation, not a corner case: since the
>    kill-switch began hedging rather than closing on trip (`7c8cc51`),
>    positions stay open and floating loss keeps accruing past the limit.
>    `assistant_answers_test.dart`'s own fixture used the same unclamped
>    subtraction, which is why the suite stayed green.
> 2. **Six stale "10%" drawdown comments**, left by `7c8cc51` when it raised
>    the ceiling to 20%. Values were all updated; not one comment was.
>    `types.ts` — the file CLAUDE.md designates source of truth — misstated a
>    risk parameter by 2×. No user-facing text was ever wrong.
> 3. **`EquityHistory`'s duplicate guard was dead code.** It required the
>    timestamps to match as well as the equity, but the caller stamps each
>    append with `DateTime.now()`, so readings ~30s apart never collided and
>    every repeat was retained — the opposite of what its own doc claimed.
>    A still market consumed the whole 120-sample window.
> 4. **The folded "Other" bar segment rendered with no figure.** Callers
>    resolved a legend value by matching on `label`, and the synthesised
>    bucket matches no input label, so the entry aggregating the most symbols
>    was the only one without a number. `bucketSegments` now returns
>    `BucketedSegment`, carrying the input labels each segment was built
>    from; both call sites sum over those. Affected the Dashboard's Exposure
>    card and Analytics' Per-Symbol Performance card.
> 5. **`pnlThreshold` alerts matched symbols case-sensitively** while price
>    and trend rules matched case-insensitively, so a spelling a `priceCross`
>    rule survived made a `pnlThreshold` rule silently never fire.
>    `AlertEvaluationController` had no direct test coverage at all; it now
>    has five.
> 6. **`no_raw_colors_test` had a hole**: `Color.fromARGB`/`Color.fromRGBO`
>    matched neither of its two patterns, so either could have reintroduced a
>    hard-coded colour with the suite green. Latent — nothing used them.
> 7. `RegimeTimelineBar`'s Semantics label interpolated a nullable symbol
>    unguarded, where the visible label two lines down guarded it.
>
> **The desk-check's "three known false positives" note (repeated at several
> points below) was itself wrong, and Phase 25 corrected it.** The real cause
> was never `? :` ternaries: the format-arity scan ran over raw source, so a
> comma sitting inside a `//` comment between two `StringFormat` arguments was
> parsed as an argument separator. `deskcheck.py` now scans comment-stripped
> source for that check, the tree desk-checks clean, and the tool gates CI
> (`docs/MQL5_DESKCHECK_PLAN.md`, `mt5_ea/scripts/test_deskcheck.py`). The
> historical "N known false positives" notes further down this document are
> left as-is — they are dated snapshots of what the tool reported at the time,
> not a claim that still holds.
>
> **Verified sound while reviewing, worth not re-auditing:**
> `symbol_breakeven_calculator.dart` matches `BasketManager.mqh:569`'s
> `ComputeSymbolCloseBuffer` line for line; `SymbolBreakevenCloseManager`'s
> slot reuse and one-shot disarm are correct; the magic-band collision fix in
> `7c8cc51` correctly upper-bounds `IsRescueMagic`; `alert_evaluator.dart`'s
> edge-trigger logic is clean; `checkDrawdown` and `computeRiskBudget` fail
> open consistently.
>
> **Deviations from this plan already made, and why** (all deliberate, not
> drift):
> - Phase 2's panel is its own section above the position cards, **not** inside
>   `_PositionGroupCard` as written below. Those cards are keyed by grid
>   *deploy*, so two grids on one symbol would have shown two averages — which
>   is not "per pair".
> - Phase 1's audit turned up a **second** unguarded control beyond PANIC:
>   `Cancel Pendings` fired immediately. It is now confirmed, which overrides a
>   test that had asserted the old behaviour.
> - Phase 3's v1 app control arms with the EA's own configured buffer defaults
>   only — no `flatFloor`/`spreadMult`/`pctOfPrice` override fields are exposed
>   in the UI, even though the wire schema supports them. The plan's Phase 3c
>   didn't call for overrides explicitly, and exposing three unvalidated
>   tuning knobs before a single demo-account close has been observed would
>   outrun what's actually been proven safe. The override path already exists
>   end-to-end (schema, EA parsing, slot snapshotting) for whenever it's
>   wanted — only the UI surface is deferred.
> - Phase 3's `SET_SYMBOL_BREAKEVEN_CLOSE` control is deliberately **not
>   optimistic**, unlike the Basket Target/Trail/Time Exit switches it sits
>   beside. Those three's own doc comments already flag optimistic local state
>   as a known weakness for a one-shot rule (it can keep reading "armed" after
>   the EA has already disarmed it on its own). This one reads its armed
>   state, live net and live buffer straight from `BASKET_STATUS`'s new
>   `symbolBreakevenClose` array instead, at the cost of a sub-second display
>   lag rather than a potentially indefinite stale one.
> - Phase 4's `AlertRule` uses one generic `AlertDirection {up, down}` reused across all four rule
>   kinds (crossing above/below a price, moving up/down a percent, P&L rising/falling to a threshold,
>   trend flipping to UP/DOWN), rather than a bespoke enum per kind — one fewer concept for the
>   creation sheet to teach, and `alert_evaluator.dart`'s edge-trigger logic is identical in shape
>   across all four either way.
> - Phase 4's `pnlThreshold` alert watches a **symbol's whole net P&L** (every leg, managed and
>   hand-opened, both sides summed), not a single (symbol, side) the way Phase 2's panel deliberately
>   keeps separate. `AlertRule` has no side selector: an alert threshold is a simpler "is this pair
>   costing/making me X" trip-wire than the panel's per-leg breakdown, and adding a side field would
>   have meant asking a hedging-account trader to pick a side before every quick-add.
> - Edge-trigger state (`conditionMet`) and cooldown bookkeeping (`lastFiredAt`) live **on the
>   `AlertRule` itself**, persisted with it, rather than in a separate in-memory evaluator-state store.
>   Keeps a rule's arm/fire history alive across an app restart — without it, a restart mid-armed-state
>   would forget the condition was already true and could refire on the very next tick — at the cost of
>   one extra SharedPreferences write per rule per state transition (not per tick: unchanged readings
>   are filtered before the write, see `AlertEvaluationController._apply`).
> - Phase 5a's `humanAckLabel` does **not** literally use this plan's own "Rescue armed" example for
>   `RESCUE_HEDGE`: that command's ACK carries no `mode`, so the same label would also show for
>   RELEASE/FLATTEN_HEDGE/FLATTEN_BOTH, one of which it would misdescribe. Every command whose ACK
>   spans more than one outcome (`RESCUE_HEDGE`'s modes, every `enabled: true/false` toggle) gets a
>   mode-neutral label instead — consistent with Phase 3c's "copy states the limit honestly" rule.
> - Phase 5b's bridge audit found 19 `sendError` call sites, not 15 — but only 15 distinct `code`s
>   (`GRID_RISK_EXCEEDED` alone covers 4 sites), so "15" already meant unique codes and nothing here
>   was missed. Of those 15, every risk-guard `reason` was already a full sentence; the two genuine
>   gaps were `SIGNATURE_INVALID` (carried a snake_case internal token — `invalid_timestamp` etc. —
>   as its wire `detail`, now `describeVerifyFailure` in `hmac.ts`) and `INVALID_ENVELOPE`/
>   `INVALID_PAYLOAD` (a bare ajv error dump with no framing sentence, now `describeValidationFailure`
>   in `wsServer.ts`, which keeps the ajv detail but puts a plain sentence in front of it).
> - Phase 5c's `mt5_ea` audit found two genuine jargon leaks reaching `RESCUE_REJECTED`/
>   `PROFIT_CYCLE_REJECTED` (an EA input's compiled name, `InpRescueAdoptForeignMagic`, told the
>   trader to go set it; a rejection echoed the wire payload's own `targetTicket` field name back
>   verbatim) — both are string-literal fixes, no guard logic changed. Everything else already read
>   as a full sentence, including terms this app's own UI already uses elsewhere (`magic`, `ADX`,
>   `HEDGING`/`NETTING`) — those are established vocabulary here, not drift, and were left alone.
> - Phase 7a's baseline was actually **837** Flutter tests, not the 841 this board had quoted since
>   Phase 8 — verified by running the full suite on `e72c54e` (Phase 6's commit) before touching
>   anything. The 841 was already stale; this board now quotes the number actually measured.
> - Phase 7a moved every class to a **public** name (`PositionGroupCard`, not `_PositionGroupCard`,
>   etc.) rather than keeping them file-private, since they now live in their own files and several
>   are imported across more than one of them (e.g. `InfoChip` is used from both
>   `position_group_card.dart` and `profit_cycle_panel.dart`; `EditSheetRow` from three files).
>   `_SwipeBackground` is the one exception — used only inside `position_group_card.dart` itself, so
>   it stayed private. The extracted `hedgeUnavailableReason` helper was renamed
>   `hedgeUnavailableReasonFor` to avoid colliding with the unrelated same-named getter already on
>   `AccountInfo` (`core/models/account_info.dart:78`), which answers a different question (why an
>   *account* can't hedge, not why a *margin mode string* can't) with different wording.
> - Phase 7b's "Hedge All" and the Unmanaged section's count are scoped to what search/filter
>   currently leaves **visible**, not the account's full unmanaged set — a trader who has searched
>   down to one symbol and taps Hedge All should not silently arm a rescue on a position the filter
>   is hiding. This wasn't spelled out in the plan but follows the same "no destructive assumptions"
>   principle CLAUDE.md states for risk guards.
> - Phase 7b's "Collapse all" reuses the key-swap trick `CollapsibleSectionCard.forceExpanded` already
>   established (a changed `Key` retires an `ExpansionTile`'s state and rebuilds it fresh) rather than
>   an `ExpansionTileController`, for the same churn-avoidance reason that file's own doc comment
>   gives. `PositionGroupCard` gained a `collapseSignal` int (default `0`, so ordinary rebuilds are
>   unaffected) that Positions bumps on every "Collapse all" tap.
> - Phase 12's `structure_map_screen.dart` keeps its own private `_SectionCard` rather than being
>   forced onto the new shared `AppSectionCard` — that file's card is an `ExpansionTile` with a badge,
>   rows and notes, a different shape than `AppSectionCard`'s static title-plus-child, and unifying
>   them would have meant bending one to fit the other for no shared behaviour.
> - Phase 12 migrated `ColorAccentExpansionPanel` (`position_group_card.dart`, also used by
>   `positions_tab.dart`) off `MaterialColor` alongside `CollapsibleSectionCard`, though the plan named
>   only the latter — it's the same `MaterialColor accent` pattern duplicated a third time, and leaving
>   it untouched would have blocked the colour-literal sweep on `positions_tab.dart` from reaching zero.
> - Phase 12 dropped `CollapsibleSectionCard`'s old `MaterialColor accent` param immediately rather than
>   keeping both side by side — the plan's text said keep both "until nothing else references it," and
>   after migrating `settings_tab.dart`'s four call sites nothing did, so carrying the dead parameter
>   forward would only have been backwards-compatibility cruft for a signature this codebase doesn't
>   publish externally.
> - Phase 12's `recommendation_card.dart` had a dead `recommendationWarningColor` constant that nothing
>   referenced; it was deleted rather than converted to a token, since it could no longer be `const`
>   once theme-driven and there was no call site left to justify keeping it either way.

## Context

The Rescue Hedge ratchet/deleveraging work is finished and pushed. This is a new effort with two
halves: **three features the user asked for**, and **a usability pass**, including one real bug found
while researching it.

### The three requested features

1. **Average price of open trades per pair, weighted by lot size.** 1 lot @ 20 + 2 lots @ 10 →
   `(20×1 + 10×2)/3 = 13.333`. Must show **BUY and SELL separately and at the same time**, plus
   **distance to breakeven**, and allow **SL/TP editing per side**.
2. **Automatically close at breakeven, per symbol, without losing money to slippage.**
3. **Alerts** when a pair reaches a price, or starts to trend.

### What research established

**Feature 1 needs no wire change.** `BASKET_STATUS` already emits `symbol`, `direction`, `volume`,
`openPrice`, `currentPrice`, `swap`, `commission` per position (`BridgeEA.mq5:3086-3117`), and
`BasketPosition` already parses `volume`/`openPrice` (`basket_status.dart:43,46`). Pure app-side.

**Feature 2 is new, and the naive version loses money.** Two managers look adjacent, neither does it:
`GlobalBreakevenManager` (`BasketManager.mqh:455`) **moves stops** via `LockWinningLegsToBreakeven()`
and never closes; `BasketTargetManager` (`:303`) **does** close — `ComputeBasketFloatingProfit() >=
m_targetMoney` → `NukeAll()` (`:325-336`) — but whole-basket and one-shot. So "close at breakeven"
looks like target `0`, and **that closes negative every time**:

1. `Update()` runs off `OnTimer`, not per tick — price moves between crossing and check.
2. `NukeAll()` closes via `OrderSendAsync`; each leg fills separately, after submit.
3. Closing-side commission isn't fully accrued in `GetPositionCommission()` until the deal settles,
   so a basket reading `0.00` can settle below zero.

The buffer above zero **is** the feature. It **cannot guarantee no loss** — slippage is unbounded in
a gap. It makes a loss unlikely and bounded in normal conditions, and the copy must say exactly that,
in the register this codebase already uses for "a hedge does not reduce a loss".

**Feature 3: the EA currently throws trend direction away.** `MarketRegimeAnalyzer.mqh:205`:

```
double smaSlopePips = MathAbs(smaBuf[0] - smaBuf[smaBarsNeeded - 1]) / PipSize(m_symbol);
```

`MathAbs` means `MARKET_REGIME` reports trending-vs-ranging but never **up vs down**. The magnitude is
still needed for the classification at `:222`, so the fix is additive: keep `smaSlopePips` as-is and
add a `direction` field — no existing consumer breaks. Also, the analyzer is **one instance bound to
the attached chart symbol** (`m_symbol`), which `ProfitCycle.mqh` already calls out as the reason it
does not reuse it (`mt5_ea/README.md:906-908`). Extending it to watchlist symbols resolves that known
limitation. Ticks already stream for up to **20** symbols (`subscribeSymbols.schema.ts:22`).

**Notification groundwork exists.** `flutter_foreground_task: ^9.2.2` is already a dependency and
`ensureNotificationPermission()` (`background_keepalive_service.dart:42-47`) already handles the
Android 13+ permission, with manifest entries in place. That plugin owns one *persistent service*
notification, so distinct alerts need `flutter_local_notifications` (one new dep).

**`MODIFY_SL_TP` already has four scopes** (`modifySlTp.schema.ts:20-23`): `ticket`, `orderId`,
`applyToAll`+`ticket` (symbol-wide), and account-wide. Per-side is one additive optional `direction`
field — not a new command.

### Usability findings (severity order)

The codebase is disciplined — **zero** TODO/FIXME/HACK across all three tiers, empty/loading states
handled throughout, and the ACK→toast path deliberately uses a **deny-list** (`_silentAckTypes`,
`dashboard_notifier.dart:115`) so a new command can never silently lose its confirmation. That
reasoning stays. The gaps are specific:

- **A (bug). PANIC fires `NUKE_ALL` on one tap, no confirmation.** `main_screen.dart:150-154` →
  `chart_trading_provider.dart:81` → `dashboard_notifier.dart:219`. Visible on all five tabs, beside
  the account dropdown. Every lesser action confirms: `emergency_panel.dart:164 _confirm()` gates all
  five of its buttons, `emergency_actions_panel.dart:294 _confirmAndRun()` gates Scale Out and
  account SL/TP, `positions_tab.dart` has 10 `AlertDialog`s — and `emergency_panel_test.dart:88`
  asserts *"Panic Break-Even requires confirmation before firing"*. The most destructive control is
  the only unprotected one, and a test protects the lesser one.
- **B. Raw wire protocol reaches the trader.** `dashboard_notifier.dart:1071` renders
  `'$ackType accepted'` from `wsServer.ts:1544` — "NUKE_ALL accepted", "SET_GRID_RUN_MODE accepted".
  Errors at `:1075` render raw codes, and `detail` is optional (`wsServer.ts:1555`) so some arrive
  bare: `ACCOUNT_NOT_AUTHORIZED`, `DAILY_LOSS_LIMIT_EXCEEDED`, `GRID_RISK_EXCEEDED`,
  `MARGIN_REQUIREMENT_EXCEEDED`, `SLIPPAGE_EXCEEDED`, +10 more.
- **C. No manual reconnect.** `connection_status_badge.dart:52-69` offers only Copy/Close.
- **D. Positions tab doesn't scale.** 2791 lines, plain `ListView` (`:78`), no search/filter/sort —
  and the app's most safety-critical screen.
- **E. Accessibility thin** — 0 `Semantics()`, 1 `HapticFeedback`, 16 tooltips. Deliberately **not
  scheduled**; recorded so it isn't lost.

## Decisions taken

- PANIC gets a **confirmation dialog**.
- Breakeven auto-close is **per symbol**; buffer shape delegated to me (Phase 3a).
- Average panel: **weighted entry + distance to breakeven, both sides at once**, plus per-side SL/TP.
- Alerts: **all four conditions**, **trend extended to watchlist symbols**, **evaluated app-side**.
- Order: **PANIC fix → features → remaining usability.**
- All three tiers in scope; genuinely exercised in Phases 2, 3, 4 and 5.

---

## Phase 1 — Gate the PANIC button (app)

**1a.** `emergency_panel.dart:164 _confirm()` and `emergency_actions_panel.dart:294 _confirmAndRun()`
are the same function twice. Extract `lib/widgets/confirm_destructive_action.dart` and repoint both.
No behaviour change; 1b reuses it rather than adding a third copy.

**1b.** `main_screen.dart:150-154` calls it before `panicCloseAll()`. The dialog **names what will
happen** — counts and live P&L are already in `dashboard_state`: *"Cancels 4 pending orders and
force-closes 3 open positions (currently −212.40)."* With nothing open, say so; don't fire a no-op.
Update `chart_trading_provider.dart:65-80`'s doc: the **lockout bypass stays** (a Safety Lockout must
never block closing out); only confirmation is added.

**1c.** Audit every closing/cancelling/reversing command (`nukeAll`, `closeAllPositions`,
`cancelPendings`, `reverseAllPositions`, `scaleOut`, `closePosition`, `reducePosition`, `endRescue`,
`stopProfitCycle`) for a confirmation; add via the shared helper where missing. Record as a table in
`android_app/README.md`.

**Tests:** mirror `emergency_panel_test.dart:88` — tap fires nothing, confirm fires, cancel doesn't;
plus the dialog naming real counts.

---

## Phase 2 — Per-pair weighted average, both sides (app + bridge + EA)

**2a. Pure calculator.** `lib/core/utils/position_average_calculator.dart`, following
`rescue_calculator.dart`/`grid_calculator.dart` (no widgets, fully unit-tested):
`weightedAverageEntry = Σ(openPrice × volume) / Σ(volume)`, grouped by **(symbol, direction)** so BUY
and SELL never blend — averaging a BUY at 20 with a SELL at 10 describes no real exposure. Returns
both groups, plus per side: total volume, net floating P&L, and **distance to breakeven** in price,
pips and money. Reuses `price_points_converter.dart` and `formatQuoteDistance`
(`positions_tab.dart:929`).

**2b. Judgment call, flagged.** Distance-to-breakeven was requested; cost-adjusted breakeven price
was not. But swap + commission mean the raw average is not where you exit flat — and Phase 3's
auto-close triggers on true cost-inclusive money, so leaving them unreconciled would let the panel
contradict the auto-close. Resolution: **headline is the raw weighted average and its distance, as
asked**; where `swap + commission` is non-zero, a small secondary line shows the cost-inclusive
figure. Never a second headline number, never hidden — mirroring how `bankedCost` sits beside banked
profit rather than being netted into it.

**2c. Rendering.** A per-side block in `_PositionGroupCard`'s header (`positions_tab.dart:1281`).
Managed and unmanaged stay **separate**, per the existing rule that `totalFloatingPnl` excludes
hand-opened positions.

**2d. Per-side SL/TP (tier-crossing).**
- **Bridge:** optional `direction: {enum:["BUY","SELL"]}` on `modifySlTp.schema.ts`, meaningful only
  with `applyToAll`, narrowing the symbol batch to one side. Additive; omitted = today's behaviour.
- **EA:** the `applyToAll` sweep gains a `POSITION_TYPE` filter. No new command or code path.
- **App:** `ModifySlTpPayload` gains `direction`; `_ModifySlTpSheet` (`:2026`) already has the
  `applyToAll` switch and needs only a side selector. Its rule holds: **blank = "leave unchanged",
  never "clear"** — the EA never leaves a position unprotected.

**Tests:** the user's own example (1 @ 20 + 2 @ 10 → 13.333), mixed buy/sell isolation, single-leg,
zero-volume guards; schema bounds + backward compatibility; a widget test that both sides render.

---

## Phase 3 — Breakeven auto-close, per symbol, slippage-buffered (EA + bridge + app)

**3a. The buffer — chosen for crypto, forex and commodities together.** A flat number cannot work,
and this codebase has learned it **twice**: "150 pips" silently meant `$1.50` on gold, then a flat
`$15` meant nothing on BTCUSDc (`mt5_ea/README.md:762-780`). Both times the fix was a `max()` of a
scaling term and a spread term (`RescueFallbackHedgeSlDistance`). Mirror that, with three terms
because three different things dominate by asset class:

```
buffer = max(
  flatFloor,                                        // never ~0: covers unaccrued closing commission
  Σ(spread_i × volume_i × moneyPerPrice_i) × mult,  // real cost of crossing the spread on every leg
  Σ(openPrice_i × pct × volume_i × moneyPerPrice_i) // scale-free slippage floor, for when the quoted
)                                                   // spread is misleadingly tight (crypto, news)
```

`moneyPerPrice_i = tickValue/tickSize`. Constants are EA inputs clamped by `const` bounds that are
deliberately **not** inputs — the rule `BridgeEA.mq5` already states for `kMinDrawdownPercent`.
**Defaults are starting points requiring demo validation, not validated values** — stated plainly
because this file has shipped unvalidated constants twice and paid both times.

**3b. The manager.** `SymbolBreakevenCloseManager`, modelled on `BasketTargetManager` (`:303`):
one-shot per arming, re-armed by command. Factor `ComputeSymbolFloatingProfit(symbol)` out of
`ComputeBasketFloatingProfit()` so both share one number, exactly as
`BasketTargetManager`/`BasketEquityTrailManager`/`GlobalBreakevenManager` already share it
(`:480-488`). Closes **only that symbol's** positions via `ReducePositionByTicket`'s existing submit
path — never `NukeAll()`, which is basket-wide.

**Invariant note.** The EA's rule is *a live tuning change may only ever REFUSE a future action;
never CLOSE or OPEN*. This manager closes — but so does `BasketTargetManager`; both are **explicitly
armed features**, not tuning. To keep the rule intact the **buffer is snapshotted at arm time**, like
every economic value in `RescueSlot`. Changing it mid-flight must never cause a close that otherwise
wouldn't happen.

**3c. Wire + app.** New `SET_SYMBOL_BREAKEVEN_CLOSE` schema following `setBasketTarget`'s shape;
relay routing; single-`accountId`, never `broadcast` — a symbol means nothing on another terminal.
Armed state, live net and distance ride back on the existing `BASKET_STATUS` broadcast as a
`symbolBreakevenClose` array rather than minting a new stream. The control sits in the Phase 2
per-pair panel, where the average and distance already are — which is what makes it legible.
**Copy states the limit honestly:** unlikely and bounded, not guaranteed.

**Tests:** Dart mirror of the buffer arithmetic (the `rescue_calculator.dart` precedent) across a
forex, a metal and a crypto case; schema bounds; MQL5 desk-check.

---

## Phase 4 — Price and trend alerts (EA + bridge + app)

**4a. EA: give the regime engine direction and per-symbol coverage.**
- Add `"direction":"UP"|"DOWN"|"FLAT"` to the `MARKET_REGIME` payload, derived from the **signed**
  SMA slope. Leave `smaSlopePips` absolute — `:222`'s classification needs magnitude, and keeping it
  unchanged means no existing consumer breaks.
- Extend `MarketRegimeAnalyzer` from one chart-bound instance to per-symbol handles over the EA's
  existing watch list, **mirroring `ProfitCycle.mqh`'s per-symbol M5 ADX/ATR handle cache and its
  release when the last user of a symbol goes away** (`mt5_ea/README.md:906-908`). Reuse the existing
  `SUBSCRIBE_SYMBOLS` watch list — do not invent a second symbol list. Cap stays 20.

**4b. Bridge.** `TICK` is pass-through (`tick.dart`: "not one of vps_bridge's schema-validated message
types — the bridge forwards whatever `type` the EA sends"). **Verify whether `MARKET_REGIME` is
likewise pass-through**; if so this phase needs zero bridge changes, and if it is validated, widen it
for `direction`. Confirm before assuming.

**4c. App: rules, evaluation, delivery.**
- `lib/core/models/alert_rule.dart` — id, symbol, kind (`priceCross` / `trendFlip` / `percentMove` /
  `pnlThreshold`), threshold, direction, `anchorPrice`, enabled, one-shot vs repeating, cooldown.
- `lib/core/settings/alert_rules_repository.dart` — SharedPreferences, following
  `watchlist_repository.dart` / `execution_preset_repository.dart`.
- `lib/core/utils/alert_evaluator.dart` — **pure functions**, the house pattern. Two rules that must
  be right or the feature is unusable:
  - **Edge-triggered, not level-triggered.** Evaluate against the *previous* tick as well as the
    current one, so a price resting on the level fires once, not on every tick. Re-arm requires the
    condition to go false again (plus a cooldown as a backstop).
  - **`percentMove` anchors at arm time.** "1% from here" needs the price when the rule was created
    stored on the rule — same snapshot-at-arm discipline the rescue slots use.
  - `pnlThreshold` reuses Phase 2's per-pair P&L, so it costs little on top.
- `lib/core/notifications/alert_notifier.dart` — posts via the new `flutter_local_notifications` dep
  and **reuses the existing `ensureNotificationPermission()`** rather than adding a second permission
  path.
- Evaluation hooks into `DashboardNotifier._handleMessage`, where `TICK` and `MARKET_REGIME` already
  land — no new stream, no polling.
- UI: alert management on the **Activity tab** beside Market Watch (the market-monitoring surface),
  with quick-add from a symbol row and from a position. Behind a `showAlerts` feature flag registered
  in `feature_flag_catalog.dart`, defaulting **on** (nothing here trades).

**4d. The honest limitation, in the UI and not just the README.** App-side evaluation means a rule
only fires while the app is running or inside the background keep-alive window (default 10 min) — an
overnight level is missed. The rule-creation screen must **say so at the point of creation**. A
trader who trusts a level that silently never fires is worse off than one who never set it. The
existing keep-alive duration setting is the natural cross-link.

**Tests:** `alert_evaluator_test.dart` — crossing fires once and not repeatedly; re-arms only after
the condition clears; `percentMove` measures from the stored anchor; trend flip fires on the
transition, not on every candle of an ongoing trend; a disabled rule never fires. Plus a widget test
that rule creation surfaces the app-must-be-running caveat.

---

## Phase 5 — Plain language, end to end (app + bridge + EA)

**5a. App:** `lib/core/utils/wire_labels.dart`, modelled on the existing
`core/network/connection_error_formatter.dart` which already does this for socket errors.
`humanAckLabel(ackType)` → "Closed everything", "Rescue armed"; `humanGuardMessage(code, detail)` → a
plain sentence plus what to do. Repoint `dashboard_notifier.dart:1071`/`:1075`. **Preserve the
deny-list**: unmapped types fall back to a readable transformation so a new command still gets a
confirmation. `code` stays machine-stable — `kOverridableGuardCodes` (`blocked_action.dart:15`)
matches on it. `blocked_action_card.dart` renders `reason` and inherits the fix free.

**5b. Bridge:** audit all 15 `sendError` sites; any passing only a code gets a trader-readable
`detail`. `code` untouched.

**5c. EA:** `RESCUE_REJECTED` / `PROFIT_CYCLE_REJECTED` already carry a human `reason`
(`mt5_ea/README.md:734`); fix drift into jargon. **String literals only** — no logic, no gating.

---

## Phase 6 — Connection recovery (app)

`WebSocketService.reconnectNow()` — cancel `_reconnectTimer`, reset `_reconnectDelay` to
`AppConfig.initialReconnectDelay` (reusing the reset path at `:79`), reconnect immediately, no-op
while already connecting. Surface as "Retry now" in `connection_status_badge.dart`'s dialog and on the
badge when disconnected. Route the "Not connected" dead buttons (`strategy_x_grid_form.dart:691`,
`strategy_z_vwap_form.dart:208`) to the same affordance.

---

## Phase 7 — Positions tab: split, then scale (app) — **done**

Last: largest churn, most safety-critical screen, and Phases 1-3 will have added tests to it.

**7a. A move, not a redesign** — into `features/positions/widgets/`:

| New file | Classes moved (current line) | ~lines |
|---|---|---|
| `unmanaged_position_card.dart` | `_UnmanagedSectionHeader` (212), `_UnmanagedPositionCard` (410) | ~730 |
| `rescue_panel.dart` | `_RescuePanel` (1054) | ~175 |
| `profit_cycle_panel.dart` | `_ProfitCyclePanel` (944) | ~110 |
| `position_group_card.dart` | `_ColorAccentExpansionPanel` (1228), `_PositionGroupCard` (1281), `_PnlBadge` (1776), `_TranchePositionRow` (1795), `_PendingOrderRow` (1935), `_InfoChip` (1991) | ~760 |
| `sheets/` ×3 | `_ModifySlTpSheet` (2026), `_ScaleInSheet` (2185), `_ModifyGridSheet` (2348), `_EditSheetRow` (2739), `_SwipeBackground` (2761) | ~760 |

Leaves `positions_tab.dart` a ~200-line shell. **No behaviour change** — `rescue_control_test.dart`
(37 tests) and the Phase 1-3 tests must pass untouched; that is the proof the move was clean.

**7b. Then scale it:** search by symbol/ticket/tranche, filter open vs pending vs unmanaged,
collapse-all. Reuse `CollapsibleSectionCard` and `_ColorAccentExpansionPanel`.

---

# Phases 8-15 — Design system, dual theme, and an Execution tab that reads top-to-bottom

A second effort on the same branch, continuing this board. Two problems, one pass.

**There is no design system.** All theming lived in ~48 inline lines of `android_app/lib/app.dart`:
light mode was a bare `ColorScheme.fromSeed(seedColor: Colors.teal)` with nothing else set, dark mode
five hardcoded hexes — one of which (`#1E222D`) was *re-hardcoded* in
`collapsible_section_card.dart:54`. Below that: 39 `Colors.green*`/`Colors.red*` P&L sites across 14
files, ~50 more scattered accent swatches, 18 raw `Color(0x…)` values, six files independently
recomputing `isDark` and branching, no type or spacing scale, four private copies of
`_SectionCard`/`_MetricTile`/`_StatTile`, and — in a trading app — **zero charting**.

**The Execution tab has two ways to buy and sell, one of them hidden.** The ticket ends in a sticky
BUY/SELL footer, but `_AdvancedParametersPanel` (`command_bar_screen.dart:1444`) also held **Strategy
X Grid** and **Scalping (VWAP)** buttons opening full-height sheets — separate deploy paths, buried
under a collapsed panel. Worse, a **"Strategy" dropdown already sat at the top of the same screen**
(`command_bar_screen.dart:339`), but it is `ExecutionStrategy {scalper, intraday, position}` — a
*preset grouping*, not a deploy method. Two unrelated things, both called "Strategy". And direction
was chosen **last**, at the footer, which is why the SL/TP help text needed four paragraphs explaining
that a typed price *infers* which side you meant and that switching sides silently mirrors your stop.

### Decisions

- React is a **design spec**, Flutter is the product. The `.jsx` is never shipped or bundled.
- Nav: Dashboard, Positions, [Execution FAB], Analytics, AI Assistant. Settings moves to an AppBar
  gear icon — which `README.md` already describes as how you reconfigure.
- Charts are hand-written `CustomPainter`s. No new dependency.
- The **AI Assistant is deterministic and on-device**: it composes answers from
  `StrategyRecommendation`, `MarketRegime`, `RecommendationRiskBudget`, `BasketStatusPayload` and
  `SymbolExposureEntry`. **No LLM, no network call, no new secret.** That keeps `CLAUDE.md`'s
  no-hallucination rule and the HMAC trust boundary intact, and the copy says what it is rather than
  implying a model.

**No schema, wire payload, or risk-guard changes anywhere in 8-15.** `vps_bridge` and `mt5_ea` are
untouched. PANIC keeps its confirmation, its always-enabled state and its deliberate lockout bypass.

---

## Phase 8 — Design tokens and dual theme (app) — **done**

New `lib/core/theme/`: `app_colors.dart` (raw hex — the only place a colour literal is allowed in
`lib/`), `app_tokens.dart`, `app_spacing.dart`, `app_typography.dart`, `app_theme.dart`,
`theme_context.dart`, `theme_mode_repository.dart`, `theme_mode_providers.dart`.

| Token | Dark | Light |
|---|---|---|
| `background` | `#0A0B10` | `#F6F8FA` |
| `surface` | `#141620` | `#FFFFFF` |
| `surfaceRaised` | `#1C1F2E` | `#FFFFFF` + shadow |
| `border` (1px) | `#2A2E42` | `#E2E8F0` |
| `textPrimary` | `#FFFFFF` | `#0F172A` |
| `textSecondary` | `#8E95A5` | `#64748B` |
| `brand` — FAB, active nav, primary CTA | `#F59E0B` | `#D97706` |
| `positive` — profit, connected | `#10B981` | `#0D9488` |
| `negative` — loss, limits, PANIC | `#F43F5E` | `#E11D48` |

**Colours are a `ThemeExtension`; spacing/radius/stroke/motion are plain `const` statics.** Colours
earn the extension because six widgets already recompute `isDark` by hand, because `lerp` makes the
now-user-toggleable theme switch animate rather than snap, and because a widget test can pump custom
tokens with no global mutable state. The scales stay `const` because they are brightness-invariant and
because routing them through a context lookup would drop `const` at ~200 `SizedBox`/`EdgeInsets` call
sites and fight `prefer_const_constructors`.

`AppTokens.pnl(value)` is the single sink for all 39 scattered green/red P&L literals. **Exactly zero
resolves to `textSecondary`, not to green** — a basket sitting flat is not a winning one.

`context.tokens` falls back to `AppTokens.dark` rather than asserting non-null. That is load-bearing:
~20 widget tests pump a bare `MaterialApp` with no theme, and a `!` would null-crash every one of them
the moment a token-using widget is pumped in isolation.

**What made this additive rather than a 124-file rewrite:** `app_theme.dart` maps the token palette
onto the Material `ColorScheme` slots the codebase already reads — `outline` → `textSecondary`
(`live_metrics_panel.dart:56`, `dashboard_tab.dart:44`), `outlineVariant` → `border`, `error` →
`negative`, `surfaceContainerHighest` → `surfaceRaised`. ~90 widgets picked up the new language
untouched.

`themeMode` is persisted in plain `SharedPreferences`, mirroring `FeatureFlagsRepository` exactly, and
stored as a stable string rather than `ThemeMode.index` (an index would silently re-point if the enum
gained a value). It deliberately does **not** join `BridgeSettings`, which lives in secure storage
because it carries the HMAC secret and reads back `null` until first-run setup — while `SetupScreen`
itself needs a theme. Surfaced as an Appearance section in Settings.

**Result: 779 tests (755 baseline + 24 new), `flutter analyze` clean, zero existing tests touched.**

---

## Phase 9 — Chart primitives and equity history (app) — **done**

New `lib/widgets/charts/`, each painter's geometry in a **pure separately-tested function** — the
convention `grid_calculator.dart`, `price_axis_mapper.dart`, `position_average_calculator.dart` and
`tranche_splitter.dart` already follow.

| Widget | Geometry helper | Binds to |
|---|---|---|
| `ring_progress_chart.dart` — concentric arcs, round caps, `brand`→`negative` as usage nears the limit | `ring_geometry.dart` | Drawdown used vs `maxAccountDrawdownPercent` (default 20) from `RecommendationRiskBudget`; `marginLevelEstimate`; `remainingDrawdownPercentFor(symbol)` |
| `gradient_line_chart.dart` — Catmull-Rom→cubic stroke, vertical fade fill | `line_geometry.dart` | `EquityHistory`; stroke colour `tokens.pnl(last − first)` |
| `segmented_bar_chart.dart` — stacked rounded segments + legend | `segment_geometry.dart` | `exposureBySymbol` → `SymbolExposureEntry{openLots, pendingLots, activeRiskUsd}` |

**Not `fl_chart`.** Real charting is already delegated to the TradingView WebView, so these three are
static summary visuals that never need pan/zoom/crosshair — the exact features a chart library exists
for. A third-party widget would also push this logic into golden tests the repo has no infrastructure
for (zero goldens, no `flutter_test_config.dart`), and a transitive break would take down
`android-apk.yml`'s release APK+AAB build, not just a test.

**Nothing retains an equity time series today** — `BasketStatusPayload` is a snapshot. Add
`lib/core/models/equity_history.dart`, an immutable ring buffer (~120 samples, mirroring
`AccountSnapshot`'s existing 50/20 caps), appended per account in the `ACCOUNT_INFO` handler at
`dashboard_notifier.dart:904`. **Session-local, not persisted, no wire change** — the UI must say so
rather than implying deeper history.

---

## Phase 10 — Nav shell: bottom bar and centre FAB (app) — **done**

`BottomAppBar(shape: CircularNotchedRectangle())` + `FloatingActionButtonLocation.centerDocked`, FAB
carrying `tokens.glow(brand)`. **Not** a hand-rolled `Stack` — that loses the notch and breaks
`SnackBar` displacement, and `main_screen.dart` shows a SnackBar on every `lastOrderFeedback`.

**The tab index constants do not change.** Visual order ≠ index order:

```
Row:  Dashboard(0)   Positions(2)   [notch → FAB = Execution(1)]   Analytics(3)   Assistant(4)
```

`kSettingsTabIndex` is renamed `kAssistantTabIndex` (same value, 4); Settings becomes a pushed route
from an AppBar gear icon, and its "Also configured elsewhere" tiles must `Navigator.pop()` *then*
write `selectedTabProvider`. `kActivityTabIndex` keeps its name and value; only its nav label reads
"Analytics". Everything else in `selected_tab_provider.dart` is untouched — which is what keeps
`settings_tab_test.dart:215-237` green.

The four non-centre items **keep visible text labels**: `widget_test.dart:70/114/124/134` tap them by
label, so an icon-only bar would break all four.

---

## Phase 11 — Execution tab reorganisation (app) — **done**

The screen becomes one linear decision.

```
┌───────────────────────────────────────────┐
│ XAUUSD ▾   ● Connected  1.08512/1.08530   │  symbol + status + price
│ ⟨ Manual │ Grid │ Scalping ⟩              │  1. STRATEGY  (top level)
│ ⟨   Buy   │   Sell   ⟩                    │  2. DIRECTION (first, not last)
│ Quick fill: [0.5%] [1%] [2%] [Scalper…]   │  3. QUICK FILL (direction-aware)
│ Size 0.20 lots       Stop loss 20 pips    │  4. ESSENTIALS ONLY
│ Risk: 82.40 USD · 1.0% of equity          │
│ ▸ Advanced  TP · exact prices · comment   │  5. optional, collapsed
│          [  BUY 0.20 XAUUSD  ]            │  single action, states the order
└───────────────────────────────────────────┘
```

**11a. Strategy selector to the top.** Segmented `Manual` / `Grid` / `Scalping`, each option gated by
its existing flag (`showStrategyXMode`, `showStrategyZVwapMode`). `StrategyXGridForm` and
`StrategyZVwapForm` stop being modal sheets and become bodies of this control. **This is the fix for
"another way to buy/sell hidden under Advanced"** — one place a trade starts, and it is first on
screen. `ExecutionTab._openStrategySheet` and the two `OutlinedButton.icon`s are deleted.

**11b. Rename the existing dropdown to "Trade style."** Enum name and persisted values unchanged
(`ExecutionPrefs` persists `.name`) — a label change only, no migration. Without it, two controls on
one screen both say "Strategy".

**11c. Direction to the top.** An explicit `OrderSide? _side` set before any field is filled. This
retires `_PipsAndPriceField`'s side-inference and collapses the four-paragraph help string
(`command_bar_screen.dart:381-407`) to one sentence. Footer becomes a single `FilledButton` reading
`BUY 0.20 XAUUSD`, tinted `tokens.positive`/`tokens.negative`, disabled until a side is chosen.

**11d. Quick-fill becomes direction-aware** — presets apply SL/TP on the correct side with no
inference; risk-percent chips sit alongside.

**11e. Advanced holds only what is optional:** Take Profit, exact-price SL variants, Comment, Trade
Copier broadcast. **Stop Loss stays in the essentials, always visible** — the bridge and the EA both
independently reject any order without one, so demoting it would be a safety regression, not a
simplification. `showPipsFields` still governs the pips box in both tiers.

**Expected test changes:** `execution_tab_test.dart:34-35` (`find.text('BUY')`/`'SELL'` each
`findsOneWidget` — the footer becomes one direction-dependent button) and `:30`
(`find.text('Strategy X Grid')` `findsNothing` — Grid is now a visible top-level segment; inverting
this is the point of the phase).

---

## Phase 12 — Shared atoms and colour-literal sweep (app)

Extract `AppCard`, `AppSectionCard`, `MetricTile`, `PnlText`, `StatusPill` to `lib/widgets/`, replacing
the four duplicated private copies at `dashboard_tab.dart:337`, `structure_map_screen.dart:404`,
`live_metrics_panel.dart:42`, `activity_tab.dart:144`. They must preserve the exact section title
strings and `textTheme` roles — `widget_test.dart:64-66` and `structure_map_screen_test.dart` find by
those strings.

`CollapsibleSectionCard`'s `MaterialColor accent` is the one signature change with real reach: add an
optional token-driven accent alongside, migrate call sites, drop the `MaterialColor` param last.

Sweep order by verified density: `positions_tab.dart` (25), `command_bar_screen.dart` (13),
`settings_tab.dart` (7), `recent_activity_panel.dart` (6), `chart_order_overlay.dart` (6),
`emergency_panel.dart` (5), `smart_analysis_panel.dart` (5), tail. Mapping: `green.shade600/700` →
`tokens.positive`; `red.shade600/700` → `tokens.negative`; `amber`/`orange.shade700` → `tokens.brand`;
`teal` → `positive` or `brand` by semantics.

**One documented exemption:** leave `tradingview_chart_screen.dart`'s `#131722` alone in both the Dart
`setBackgroundColor` and the embedded HTML string — that is TradingView's own canvas colour, and
matching it prevents a flash on load. A comment already says so at line 37; extend it.

Ends by adding `test/no_raw_colors_test.dart`, walking `lib/` and failing on `Color(0x` or `Colors.`
outside `lib/core/theme/` and that exemption. This is what stops the problem re-accumulating.

---

## Phase 13 — Dashboard and Analytics redesign (app) — **done**

**Requires Phase 7a's Positions split first.**

**Dashboard:** connection pill + latency (`showNetworkLatency`); account hub rail; hero card with
equity and `PnlText` floating P&L; equity sparkline; drawdown + margin rings; exposure segmented bar;
top-3 positions by `|floatingPnl|`; inline AI nudge card extending `recommendation_card.dart`'s
existing `StrategyRecommendation` rendering (retiring its hardcoded `Color(0xFFEF6C00)` at `:295`).

**Analytics** (the Activity tab, renamed in nav only): full equity curve; grid-cycle win rate as rings
over `recentGridCycles`; per-symbol performance segmented bars; regime timeline. Structure Map entry
stays behind `showStructureMap`.

**Positions** picks up the new visual language alongside Phase 7b's search/filter/sort, keeping
`orderId` grouping, swipe-to-close, per-pair averages and all 10 confirmations.

Every new block must be gated on `featureFlagsProvider`. A new chart with no flag is a Dynamic
Visibility Engine regression even though no test catches it. `widget_test.dart:63,88` drag offsets
will need increasing as charts push content down — verify by eye that the target text is genuinely
reachable rather than just loosening the number.

---

## Phase 13b — Analytics redesign (app) — **done**

Four cards added to `activity_tab.dart` (nav-labelled "Analytics", folder still `features/activity/`
per Phase 10) between the existing Stats Grid and Execution Log, in the same card chrome
`dashboard_tab.dart`'s Equity Hero / Risk Rings / Exposure cards established -- lifted into a shared
`_PerformanceCard` here since this file needed it four times where `dashboard_tab.dart` only needed it
once each.

- **Equity curve:** `GradientLineChart` over the existing session-local `state.equityHistory` -- no new
  data source, just the full window at a taller 96px instead of the Dashboard hero's sparkline.
- **Grid-cycle win rate:** `RingProgressChart` over `state.recentGridCycles`, wins defined as
  `realizedProfit > 0`, with target-exit/give-back-exit counts and total banked P&L beside it.
- **Per-symbol performance:** `SegmentedBarChart`, proportioned by `|floatingPnl|` and signed in the
  trailing legend, same split `_ExposureCard` already uses between what proportions a bar and what the
  legend states.
- **Regime timeline:** a new `RegimeTimelineBar` (`lib/widgets/charts/`) over a new `RegimeHistory`
  model (`lib/core/models/`), coloured "Grid Safe"/"Grid Danger" green/red like the existing Market
  Regime Badge.

No new feature flag -- Phase 13's Dashboard charts weren't gated either, and these are read-only like
that page.

**Two judgment calls, both forced by what the wire actually carries:**

- **"Per-symbol performance" is live floating P&L, not a realized win/loss ledger.** `TRADE_UPDATE`
  carries no `symbol` field at all (`trade_update.dart`) -- only `orderId`/`ticket`/`tranche` -- so
  there is no way to group a *closed* trade by symbol without either a wire change (out of scope for
  Phases 8-15, which state plainly "no schema, wire payload, or risk-guard changes anywhere in 8-15")
  or a new app-side orderId-to-symbol cache whose bookkeeping this one chart does not justify. The card
  instead sums `BasketPosition.floatingPnl` by symbol from live `BASKET_STATUS` -- "which symbols are
  working for me right now" -- and is labelled "currently open positions only" so it never reads as a
  historical record it isn't.
- **`RegimeHistory` is single-symbol, unlike `EquityHistory`.** Phase 4a extended the EA's regime
  analyzer to every watchlist symbol, so `MARKET_REGIME` broadcasts for several symbols can interleave
  on one account. Buffering all of them into one timeline would draw a strip that jumps between
  unrelated pairs mid-read. Instead the buffer tracks whichever symbol most recently reported and
  discards the prior symbol's readings the moment a different one arrives -- the same "latest symbol
  wins" contract `AccountSnapshot.marketRegime` itself already has, just retained over the session
  instead of collapsed to one reading. Capacity 60, the same order as `EquityHistory` and the other
  per-account caps, for the same "grows on every broadcast, forever, on a phone" reason.

**Result: 854 tests (846 baseline + 8 new), `flutter analyze` clean, zero existing tests touched, bridge
untouched (444 tests, unaffected).**

---

## Phase 14 — AI Assistant screen (app) — **done**

New `lib/features/assistant/`: a conversational column with pre-set query pills ("Where's my
drawdown?", "What's XAUUSD costing me?", "Is this a trending market?", "What's my biggest exposure?"),
each resolved by a pure, unit-testable function over current state. **Read-only** — it never sends a
trading command, matching `SmartAnalysisPanel`'s existing "purely a read/suggest surface" posture.
Alert-driven nudges gated by `showAlerts`.

---

## Phase 15 — Design docs and React reference — **done**

`docs/DESIGN_SYSTEM.md` (token table, light/dark comparison, five screen breakdowns) and
`docs/design/metatraderx_dashboard_reference.jsx` + `docs/design/README.md`.

The `.jsx` is a **single self-contained design spec**, not an app: a `TOKENS` object transcribing
`app_colors.dart`'s hexes verbatim (not Tailwind class names — `amber-500` only approximates
`#F59E0B`, and approximate is how drift starts), an `isDarkMode` toggle, Lucide icons, and the
dashboard bound to realistic MetaTraderX values.

**No CI exclusion is needed** — all three workflows are `paths:`-filtered to `android_app/**`,
`vps_bridge/**` or their own YAML, so nothing under `docs/` triggers any of them.

**Kept honest by a test, not a convention:** `test/design_token_parity_test.dart` reads the `.jsx`,
regex-extracts `TOKENS` and asserts the hexes equal `AppColors`. It skips gracefully if the file is
absent, so the app's suite never hard-depends on a docs file.

---

## Phase 16 — Real LLM-backed AI Assistant (app + bridge) — **done**

Phase 14's Assistant was never actually AI-backed — five fixed questions, each resolved on-device by
a pure function, no model, no network call. This phase replaces that with a real one, on user
request, with three constraints given up front: provider **selectable and changeable** (Anthropic
and a general/OpenAI-compatible option, not locked to one vendor), responses **buffered** (not
streamed, v1), and a **free-text question box** (not just the five pills).

**The one architectural call this hinged on: where the API key lives.** The app has zero
HTTP-client precedent (`pubspec.yaml` — only `web_socket_channel`) and its entire secret posture
keeps credentials server-side (HMAC/JWT secrets both live in `vps_bridge`'s `.env`, never shipped in
the device build). vps_bridge already had the exact machinery this needed: `config.ts`'s proven
required-in-prod-else-warn secret pattern, the schema/validator pipeline, and a precedent for
"answered directly, before the risk guards, because it places nothing" — `GET_STRUCTURE_SNAPSHOT`.
**Conclusion: the bridge proxies the LLM call server-side**, over the existing signed WSS
connection — no new HTTP route on the bridge, no new HTTP client in the app, no API key ever
reaching the device. "Provider changeable" resolves as bridge-operator `.env` config, not an
in-app setting — the trader's phone never sees or types a key, same posture as HMAC/JWT.

**Bridge** (`vps_bridge/src/assistant/`): `llmProvider.ts`'s `LlmProvider` interface exposes exactly
one capability, a text completion — no tool-use surface exists anywhere for a model to misuse, since
CLAUDE.md's no-destructive-assumptions rule makes this a hard constraint, not a convention.
`anthropicProvider.ts`/`openAiCompatibleProvider.ts` are thin `fetch`-based adapters (no SDK
dependency — Node 20+'s global `fetch` is enough), selected by `providerFactory.ts` from
`config.assistant` at startup. `promptBuilder.ts` states the read-only/no-hallucination contract
directly in the system prompt. New `Q_ASSISTANT`/`ASSISTANT_RESPONSE` pair follows
`GET_STRUCTURE_SNAPSHOT`'s exact shape in `wsServer.ts` — answered before the risk guards, point-to-
point, never in `relay.ts`'s `forwardedToEa`. A per-connection rate limit
(`maxRequestsPerMinutePerConnection`, default 6/min) guards against runaway spend, the one guard this
bridge needed that has nothing to do with trading risk.

**App**: `core/utils/assistant_context.dart` builds the redacted context sent alongside every
question — a pure function reusing the exact `DashboardState` field reads the retired
`assistant_answers.dart` made, allow-listed by design (raw MT5 account id deliberately omitted,
secrets were never on `DashboardState` to begin with). `WebSocketService.sendAssistantQuestion` is a
plain `send*` method like every other command; `ASSISTANT_RESPONSE` needs no new message class,
reusing `BridgeBroadcastMessage` the same way `STRUCTURE_SNAPSHOT` already does.
`DashboardState.assistantConversation`/`isAssistantResponding` hold the round trip, in-memory only.
`ASSISTANT_UNAVAILABLE`/`ASSISTANT_PROVIDER_ERROR` are intercepted ahead of the general
`BridgeErrorMessage` arm so a failed question resolves inline in the chat, never as an unrelated
snackbar. `assistant_tab.dart`'s five pills are now tap-to-fill quick-starters for the text box, not
direct answer triggers — every question, canned or free-form, takes the same path to the LLM. The
preamble was rewritten to say plainly that a question and an account summary now leave the device,
since the old copy ("nothing is sent anywhere") would otherwise be false.

**Retired, not just replaced**: `assistant_answers.dart`'s per-topic pure functions (drawdown %,
exposure ranking, worst-leg costing) are gone — their exact field reads live on in
`assistant_context.dart` instead, feeding the model rather than formatting a sentence directly.
`assistant_answers_test.dart` is deleted alongside it; the surviving `AssistantQuery` enum (just the
five labels) moved to `state/assistant_quick_questions.dart`.

> **Superseded in part by Phase 17 (below):** conversation memory and read-only tool use, listed
> as out of scope here, have since been built. The "no tool-use surface" statements in this phase
> describe Phase 16 as shipped.

**Out of scope, flagged not silently dropped**: streaming responses (buffered only; the upgrade path
is chunked `ASSISTANT_RESPONSE_CHUNK`/`_DONE` messages through the same schema pipeline),
conversation memory across turns (each question is answered from the current snapshot alone), any
tool-use/action capability (deliberately never built, would need its own safety review), and
in-app provider/key configuration (flagged as a judgment call on "changeable" — if a trader-facing
picker was actually wanted, that needs a different, weaker security model and should be confirmed
first).

884 Flutter tests (873 + 11), 481 bridge tests (444 + 37), `flutter analyze` clean, `tsc --noEmit`
clean, bridge `eslint` clean.

---

## Phase 17 — Rescue Hedge on app-opened tranche positions (EA + app) — **done**

Rescue Hedge (Part 3, above) only ever accepted a hand-opened position (`magic == 0`) or another
EA's (opt-in via `InpRescueAdoptForeignMagic`). Any position this EA itself opened — including the
app's own manual EXECUTE_ORDER trades — was hard-refused with no override, by
`RescueCheckAdoptable`'s blanket `IsOurMagic` check. On user request to extend hedging to positions
the app or the EA opens, investigation ruled out a blanket "allow our own magic" flip: grid/Z-VWAP/
Envelopes/Trend/Profit-Cycle legs already run independent protection (TP1/2/3 ladders, Chandelier
trail, give-back lock, zone re-arm), and a second hedge state machine on the same ticket is exactly
the "two systems fighting over one position" scenario the refusal message warns about.

**Decided scope**: adoption extends to **EXECUTE_ORDER tranche legs only**. Every other EA-owned band
stays refused regardless of any flag. New behavior is **opt-in, off by default**
(`InpRescueAdoptOwnTranche`), mirroring `InpRescueAdoptForeignMagic`'s existing precedent.

**mt5_ea**: `IsTrancheMagic` (`BridgeEA.mq5`, mirrors `IsGridMagic`'s `rel = magic - InpMagicBase`
pattern) narrows `RescueCheckAdoptable`'s carve-out to tranche magics only, keeping the `IsOurMagic`
and foreign-magic branches structurally separate so no other EA-owned band can ever fall through.
While a tranche ticket is under active rescue, every automated mechanism that could otherwise move
its stop or close it out from under the rescue now checks `IsRescueAdoptedTicket` and skips it: FIBL
(`ArmFIBL`, which deliberately does NOT mark the leg `fiblApplied` so it retries once the rescue
ends, since FIBL only ever fires once per group), `GlobalBreakevenManager`'s sweep (shared by its
threshold arm and `PANIC_BREAKEVEN`), `MODIFY_SL_TP`'s `applyToAll`/orderId-group sweeps, and every
basket-wide close path (`NUKE_ALL`/`CLOSE_ALL`, `SCALE_OUT`, `SET_TIME_EXIT_RULE`'s auto-close,
`REVERSE_ALL`) — mirroring the exclusion the kill-switch trip handler already applied for its own
hedge legs. `RescueFinish` gives a freed leg an immediate catch-up: it retries `ArmFIBL` and calls a
new `GlobalBreakevenManager.ForceRearm()` rather than waiting for the next natural trigger, which for
FIBL may never come again. `RescueNoticeHostDeal`'s `IsOurMagic` early-out is untouched (widening it
would swallow a tranche host's own fill dispatch); its deal-booking body is now a shared
`RescueBookHostDeal`, called additively from the tranche-fill `DEAL_ENTRY_OUT`/`OUT_BY` branch so a
tranche-hosted rescue gets the same immediate host-vanished/host-trimmed detection a hand-opened host
already gets, instead of relying solely on `RescueEvaluate`'s slower polling. `SendBasketStatus`
widens its `rescueSlDistance` gate to include an opted-in tranche leg — no new wire field, since that
field's presence/absence is already the app's eligibility signal.

**No `vps_bridge` change**: `rescueHedge.schema.ts` carries no ownership/magic field, and
`RESCUE_HEDGE` forwards to the EA verbatim with zero bridge-side ownership validation — confirmed by
the unchanged 483-test bridge suite.

**App**: `BasketPosition.isHedgeable` (`rescueSlDistance != null`) is the single eligibility signal,
covering all three adoptable cases without the app re-deriving magic-band membership or EA input
state itself. The ~180-line arm-confirm dialog, previously private to `UnmanagedPositionCard`, is
extracted to `showRescueArmDialog` (`widgets/rescue_arm_dialog.dart`) since its content was already
generic over `BasketPosition` fields — both `UnmanagedPositionCard` and the new tranche-row Rescue
button call it, so the copy (and any future change to it) lives in exactly one place.
`TranchePositionRow`/`PositionGroupCard` grow the same `rescue`/`canHedge`/`showRescue`/`onArmRescue`/
`onEndRescue` params `UnmanagedPositionCard` already takes, rendering `RescuePanel` (already
ticket-agnostic) or a Rescue button gated on `isHedgeable`. The managed/unmanaged grouping in
`positions_tab.dart` is untouched — a rescued tranche leg is still `isManaged: true` and stays in its
tranche group card; only that card's row rendering changes. "Hedge All" stays scoped to the
unmanaged section this iteration — a deliberate, flagged scope decision, not an oversight.

**Verified**: `python3 mt5_ea/scripts/deskcheck.py mt5_ea/*.mqh mt5_ea/*.mq5` clean (same three
known/hand-verified ternary-double-count false positives as before, one count updated from 18→19
args after the new `adoptOwnTranche` config field); `flutter analyze` clean (one pre-existing,
unrelated deprecation warning); new `BasketPosition.isHedgeable` test group (4 cases) passes;
`vps_bridge` build + 483 tests unaffected.

---

## Phase 18 — Live prices for every symbol the app needs (EA + bridge + app) — **done**

The trader asked for the price feed to cover "all pairs instead of the one on the chart". The real
gap was narrower and worse than it sounds: the Execution tab streamed exactly one symbol (its own
picked one), and **an open position on any other pair had no live price at all** — nothing ever
subscribed it. The multi-symbol plumbing (`SUBSCRIBE_SYMBOLS` → `HandleSubscribeSymbols` →
`OnTimer` pump → `TICK`) already existed and worked; it was simply never asked for more than one
symbol. `_watchedSymbols`' own doc comment already named "Positions' open symbols" as an intended
source, unwired.

**Clarified with the user**: Market Watch as the pool (already what the symbol dropdown draws
from), symbols streamed **only when the app requests them** (already the design — the EA streams
nothing until subscribed), and **unthrottled** (already true — the only filter is a
skip-if-unchanged check).

**The constraint that shaped it: a 20-symbol cap in two tiers.**
`subscribeSymbols.schema.ts`'s `maxItems` and the EA's `SYMBOL_WATCHLIST_MAX` were both 20, and the
bridge one is a **hard rejection, not a trim** — 21 symbols fails validation and the EA keeps its
old list, taking *every* symbol dark, surfacing as an ERROR that reads like a rejected order. Both
raised to 32, with the app truncating client-side so the schema rejection is a backstop that never
fires. The three constants must move together; deliberately left a `#define` rather than an EA
input, since a static JSON-schema literal cannot read one and any input value would either be
unreachable or silently under-cut the wire contract.

**What actually costs per symbol** turned out not to be the quote read (one cached `SymbolInfoTick`,
no network I/O) but the `MarketRegimeAnalyzer` each watched symbol allocates — **four** indicator
handles (iADX/iMA/iATR/iMA-HTF). So the two limits were split: `SYMBOL_WATCHLIST_MAX` 32 for
streaming, new `REGIME_WATCHLIST_MAX` 20 for analyzers, making `g_watchedRegimeAnalyzers` a *prefix*
of `g_watchedSymbols` rather than the same length. Safe because nothing cross-indexes them — both
pump loops read their own `ArraySize`. Handle allocation stays pinned at today's 80 while streaming
grew 60%.

**App**: `_positionSymbols` is a second, derived set beside `_watchedSymbols` rather than merged
into it — the two have opposite lifecycles, and a position symbol living in the screen-owned set
would be dropped the moment the Execution tab's `dispose()` unwatched, or leak forever when the
position closed. `_effectiveWatchList()` concatenates them screen-first, de-dupes
case-insensitively and truncates to 32; **the ordering is load-bearing**, since truncation drops
from the tail and the symbol the trader is actively looking at must never be the one lost. A
`setEquals` early return in `_syncPositionSymbols` is the anti-spam gate — `BASKET_STATUS` arrives
on a timer, so without it the app would resend `SUBSCRIBE_SYMBOLS` several times a second. Guarded
on `selectedAccountId`, because folding another terminal's positions in would send that broker's own
symbol spellings to a terminal that has never heard of them; cleared on account switch.

**No pacing change, and an honest limit recorded rather than papered over**: MQL5 fires `OnTick`
only for the attached chart symbol, so non-chart symbols are necessarily polled (`OnTimer` at
`InpSocketPollMs`, 100ms) and refresh up to ~10×/second rather than truly per-tick. Platform limit,
not a throttle. The chart symbol keeps its genuine per-tick path. `mt5_ea/README.md`'s TICK entry
was **stale** — it claimed `OnTick`-only and omitted the `OnTimer` path entirely — and
`SUBSCRIBE_SYMBOLS` was absent from the inbound-message list altogether; both fixed.

**Out of scope, flagged**: the Execution screen's "Indicative" staleness label is computed inside
`build()` with no ticking clock, so a price going stale after the last rebuild stays unlabelled.
Real bug, but the fix needs a periodic rebuild whose battery cost was deliberately avoided, and
folding it into a trading-path change is the wrong place for it.

21 tests in `dashboard_notifier_symbol_watch_test.dart` (14 pre-existing, unmodified, + 7 new
covering fold-in, anti-spam, shrink-on-close, unwatch isolation, dedupe, truncation ordering and
foreign-account rejection), 483 bridge tests, `flutter analyze` clean, deskcheck's three known
false positives only.

---

## Phase 19 — Fix EXECUTE_ORDER.volume risk-%/lots misread (EA + docs) — **done**

Trader report: Scale In with 1 lot produced 3 positions sized 6–8 lots each. Root cause,
fully verified against source and **not confined to Scale In**: `OpenTrancheGroup`
(`BridgeEA.mq5`) read `EXECUTE_ORDER.volume` as risk-% of balance by default
(`InpVolumeIsRiskPercent = true`), running it through `CalculateLotSize` and splitting the result
40/30/30 across tranches A/B/C. But every app-side submission path — the Place Order screen's
"Risk %" mode (resolves to lots client-side via `RiskCalculator` before sending), its "Lots" mode,
and Scale In — already sent a literal lot number. The EA's default silently reinterpreted every one
of them, and a "1" meant as 1 lot became "1% of balance," matching both the reported "3 positions"
(the tranche split) and the 6–8 lot magnitude.

This was a known-dangerous ambiguity, not a fresh mistake: `HandleReverseAll`
(`BasketManager.mqh`) already routed around it with an explicit comment warning
`InpVolumeIsRiskPercent` "would silently reinterpret" a mirrored lot size — applied to one call
site, never closed at the source.

**Fix**: removed the ambiguity structurally rather than flipping a default. `InpVolumeIsRiskPercent`
is gone; `EXECUTE_ORDER.volume` unconditionally means literal lots now, matching what every real
caller has always sent. The one legitimate internal caller that wanted risk-percent sizing — the
Strategy Tester harness's `TesterDriverOnTick` synthesizer, via `InpTesterRiskPercent` — now
resolves that to lots at its own point of synthesis (calling `CalculateLotSize` directly, same
pattern the app already used), preserving its calibration without reopening the ambiguity.
`CalculateLotSize` itself, and `InpMaxLotCap`'s hard ceiling, are untouched — the former is still
correctly used by `DEPLOY_STRATEGY_X`/`ENVELOPES`/`TREND`/Grid deploys, which all carry their own
explicit, unambiguous `riskPercent`/`totalRiskPercent` wire field.

A per-terminal `input` whose value could silently drift from what the wire protocol means was
judged the actual hazard, not just its default — an app-side doc comment on
`command_bar_screen.dart` had literally recorded this as an *assumption* ("this screen assumes the
connected EA is configured for literal lots"), which is exactly the crack the bug fell through.
Corrected to state the now-unconditional guarantee instead.

No app or bridge code change: both were already correct (the app never sent a true
risk-percentage; `executeOrder.schema.ts`'s bound doesn't need tightening since `InpMaxLotCap` is
the real ceiling). This is an EA-only fix requiring a recompile and redeploy to the live VPS to
take effect.

`deskcheck.py`'s three known false positives only, `flutter analyze` clean (one pre-existing
unrelated warning).

---

## Phase 20 — Total SL/TP exposure per position group, open vs. open+pending (app only) — **done**

Request: for a grid deploy (or any tranche strategy) with both filled positions and resting pending
orders under one shared stop/target scheme, show the total money at risk if every SL fires and the
total money gained if every TP fires — each computed two ways, open positions only and open +
pending combined — right on the Positions tab after a trade is placed.

Every field needed was already on the wire and in the Dart models (`BasketPosition`/`PendingOrder`'s
`sl`/`tp`/`volume`/`openPrice`/`price`, normalized so an unset stop is `null` not `0`) and
`PositionGroupCard` already receives one group's positions and pending orders together — a group is
always single-symbol. What didn't exist was the money conversion aggregated per group with an
open/pending split: the only prior aggregate, the bridge's `SymbolExposureEntry.activeRiskUsd`, is
per-symbol (not per-group) and SL-only (no TP side).

**Fix**: new pure calculator `core/utils/group_exposure_calculator.dart`
(`computeGroupExposureTotals`), reusing the same per-leg formula
`grid_modify_calculator.dart`'s `riskUsd` and the bridge's `symbolExposure.ts` already establish —
`(|entry - stop| / tickSize) * tickValue * volume` — summed once over open positions and once over
open + pending. `PositionGroupCard` gained a `SymbolInfo?` param (looked up in `positions_tab.dart`
via the existing `state.symbolInfoForSymbol(symbol)`, the same lookup Multi-Symbol Price Streaming
already populates for every open position's symbol) and renders the total always visible in the
tile's header, not gated behind expansion, e.g. `SL $420.00 · +$180.00 pending   TP $650.00 ·
+$300.00 pending`. A group with no SL/TP set anywhere shows "not set" rather than a misleading
"$0.00"; the whole line is omitted until the symbol's tick meta has streamed, rather than showing a
fabricated figure. Rescue-adopted positions use their plain `sl` field like any other leg —
`rescueSlDistance` is a separate synthetic stop the Rescue Hedge machinery tracks on its own and is
intentionally not folded into this total.

App-only change, no EA or bridge touch — the money conversion runs entirely client-side from data
already being broadcast.

5 new tests (`group_exposure_calculator_test.dart`), `flutter analyze` clean (one pre-existing
unrelated warning).

---

## Phase 21 — Grid Breakeven Lock + a real trailing-stop off switch (EA + bridge + app) — **done**

Trader report: a grid deployed with a chosen outer SL had two open legs sitting on *different*
stops (62,796.60 and 62,798.38), both far above the outer SL its resting legs still carried
(60,997.94), with nothing they did having moved them.

**Root cause.** The **Chandelier ATR trail** (`UpdateChandelierTrail`, `BridgeEA.mq5`) re-prices
each armed leg's stop every `InpChandelierCheckSec` (5s). It was armed for that deploy by one of two
opt-in paths — the grid form's "Trailing stop on filled legs" checkbox, or **"Let it run"**, which
sent its own value through as `trailingStop` and so armed the trail as an invisible side effect
(`positions_tab.dart`). The small gap between the two legs is one leg having missed an update:
`ModifySlTpAsync` is fire-and-forget with no retry. Notably NOT breakeven — for a BUY, breakeven
sits *above* entry, and both stops sat below it.

Two real defects followed, both fixed here:

**1. The trail had no off switch.** `ArmTrailingForDeploy` had no inverse and `HandleSetGridRunMode`
ignored `trailingStop:false`, documented as deliberate: *"inventing one here would mean silently
WIDENING a stop that is already protecting live money."* That conflates two things — ceasing to
tighten is not widening. New `DisarmTrailingForDeploy` stops further tightening and leaves every leg
on exactly the stop it has; widening remains something only an explicit `MODIFY_GRID`/`MODIFY_SL_TP`
can do. "Let it run" and the trail are now independent switches, each passing the other's current
value through, with the trail's armed state tracked in `AccountSnapshot.trailingOrderIds` (seeded
from both arming paths).

**2. The only automatic breakeven was not controllable per-strategy.** `GlobalBreakevenManager` arms
off *account-wide* floating profit and sweeps every position via `LockAllWinningLegsToBreakeven`,
which filters on `IsOurMagic` with no grid/tranche branch — so a grid leg could be moved to
breakeven by profit earned anywhere else on the account. New **Grid Breakeven Lock**
(`GridBreakevenUpdate`, `StrategyXGrid.mqh`): an explicit enable plus per-leg triggers in points or
account currency, whichever is met first, moving that leg to its own fee-inclusive breakeven.
Runtime-settable via a new `gridBreakeven` group on `SET_EA_CONFIG` (the third sibling beside
`rescue`/`killSwitch`), with its own Settings section. While enabled, the account-wide sweep skips
grid legs, so exactly one automatic writer owns them; disabled — the default — that sweep is
unchanged.

Two guards before any write: the breakeven must not sit on the wrong side of market (the same test
the account-wide sweep applies), and it must **improve** the existing stop. That ratchet is the
load-bearing property — a grid leg can already carry a tighter stop from the trail, and writing
breakeven unconditionally there would widen a stop protecting more money. It runs immediately after
`RunnerIsolationUpdate` in the shared `OnTimer` block so it sees the trail's stop on that same tick.

Both numerics default to `0` and `enabled` to `false`, so a fresh deploy changes nothing until the
trader turns it on. Enabled with both triggers at 0 arms nothing, and is surfaced as a warning at
init, in `EA_CONFIG`'s `notes`, and against the staged draft in the UI rather than silently reading
as armed.

Also fixed in passing: `SetEaConfigPayload` in `vps_bridge/src/schemas/types.ts` had drifted from
its schema (`rescue` typed as required, `killSwitch` missing entirely). Inert — the JSON Schema does
the runtime validation — but misleading, so it now matches the `anyOf`.

`deskcheck.py`'s three known false positives only; `flutter analyze` clean (one pre-existing
unrelated warning); **492 bridge tests** (11 new) and 14 new Flutter widget tests plus 11 new model
tests. The 14 failures in `settings_tab_test.dart` are pre-existing and unrelated — confirmed by
stashing every change in this phase and re-running to an identical count (a Flutter-SDK
`ListTile`-inside-`DecoratedBox` assertion in `CollapsibleSectionCard`, untouched here).

**EA change: needs a recompile and redeploy to the live VPS before any of it takes effect.**

---

## Phase 22 — Raise the Strategy X grid-levels ceiling to 500 (EA + bridge + app) — **done**

Trader hit: `BridgeEA: rejecting grid deploy ... - gridLevels must be between 2 and 10`
(`InpMaxGridLevels`, default 10) and wanted the ceiling raised well past 200.

**Not a one-line default bump.** Every grid leg's magic number is `MagicForGridLevel(gridId, level)`
= `InpMagicBase + InpGridMagicOffset + gridId*100 + level` — a fixed-width base-100 encoding.
Confirmed directly against source: the moment any grid's `level` reaches 100 it overflows into the
next `gridId`'s digit position, and `ParseGridMagic` decodes the collision as a *different* grid's
leg — wrong TP1 harvest, wrong cancel, wrong close, wrong zone re-arm. Raising `InpMaxGridLevels`
above 99 without fixing this would have silently corrupted grid-leg attribution for any deploy that
actually used the raised range, not a hypothetical edge case. Corroborated independently:
`modifyGrid.schema.ts`'s `legVolumes[].level` was already bounded to `maximum: 99` with a comment
tying it to this exact encoding.

**Fix, agreed with the trader:** widen the encoding to base-1000 (`gridId*1000 + level`, safe for
level 0–999) and set the new ceiling to **500** — comfortable headroom, verified round-trip by hand
(`MagicForGridLevel`/`ParseGridMagic` for `(3,500)`, `(1,999)`, `(399,999)` all decode back exactly,
no boundary collisions). `InpMaxGridLevels` 10 → 500 (`StrategyXGrid.mqh`); `deployStrategyX.schema.ts`'s
`gridLevels` maximum 20 → 500; `modifyGrid.schema.ts`'s `legVolumes[].level` maximum 99 → 999 (the
encoding's true safe range, not the deploy ceiling — a resize addresses a level index that must stay
representable regardless of what any one deploy asked for) and `legVolumes` `maxItems` 20 → 500 to
match; the grid deploy form's validator 2–20 → 2–500.

**Trade-off, documented rather than hidden:** the `[InpGridMagicOffset, InpZVwapMagicOffset)` magic
band is 400000 wide, so base-1000 supports ~400 fresh grid deploys (`++g_gridSeq`) per EA session
before `gridId` itself would collide with ZVwap's band, down from ~4000 at base-100.
`RecycleGrid` reuses its `gridId` across cycles rather than incrementing (confirmed by reading it),
so this is a *deploy* count, not a cycle count, and resets on every EA restart — not a realistic
ceiling for normal use, but recorded in a comment beside the offsets for whoever touches this next.

**Left alone on purpose, per the trader's choice:** the Scalp Grid one-tap preset's own separate
soft default (`buildScalpGridPreset`'s `maxGridLevels = 20`) — a quick-start convenience, not the
path that produced the rejection; manual entry already accepts up to the new ceiling.

`deskcheck.py`'s three known false positives only; `flutter analyze` clean; **494 bridge tests**
(2 new: max-grid-size boundary, level/maxItems boundary).

**EA change: needs a recompile and redeploy to the live VPS before it takes effect.** Until then the
terminal keeps rejecting anything above 10 levels.

---

## Phase 23 — Make "Breakeven auto-close" honest: name, threshold, arm state (EA + bridge + app) — **done**

Trader report: *"Breakeven auto-close, seems it didn't work because my trade was in profit and it
didn't move the sl or anything."* Investigated against source. The feature was not broken; three
defects made that outcome inevitable, and all three were about what the app SAYS, not what the EA
does. No trading logic changed.

1. **The name said the opposite of what it does.** `SymbolBreakevenCloseManager::Update`
   (`BasketManager.mqh:778-795`) calls `CloseAllPositionsForSymbol` and never touches a stop loss —
   but in trading vernacular "breakeven" overwhelmingly means *move the stop to entry*. The (i) help
   text was already correct; the label a trader reads without opening it was not. Renamed to
   **"Close at breakeven"** (verb first) and the help text now opens with "This CLOSES every {symbol}
   position — it does not move your stop loss", then points at the two features that do move stops:
   Global Basket Breakeven and the Grid Breakeven Lock. Neither was discoverable from here before.

2. **The trigger was invisible until after arming, and far larger than "a buffer above zero"
   implies.** `ComputeSymbolCloseBuffer` returns `max(flatFloor, spreadCost, pctCost)` where
   `pctCost` is **0.1% of notional** at the `pctOfPrice = 0.001` default. For this trader's basket
   (1.69 lots @ 63,016.82, `moneyPerPrice = 1`) that is **$106.50**, not the `$2.00` `flatFloor`
   suggests. They were ~$85 short with no way to know. Now shown BEFORE arming:
   `Not armed — would close at ≈ 106.50 · net 21.45`, via a new `symbolCloseBufferPreview` wrapper
   around the existing `symbolCloseBuffer` mirror (unchanged — its doc comment already anticipated
   this use). The three buffer terms are the EA's own inputs, so the EA now reports them read-only on
   `EA_CONFIG` as `symbolBreakevenDefaults` (`{values, settable: [], bounds: {}}` — no
   effective/seed split, since they are compile/restart-only and have no override to differ from).
   **The preview returns null, showing no figure, whenever any input is missing** — deliberately
   unlike `symbolCloseBuffer` itself, whose flatFloor fallback is right inside the EA but here would
   print the smallest of the three terms as the threshold, which is the precise misreading this
   exists to correct.

3. **"It didn't arm" was silent.** The switch reads `status != null` from the EA's own broadcast —
   authoritative and correctly non-optimistic — but nothing explained a *disagreement*. Arming is
   in-memory only (no persistence anywhere in `BasketManager.mqh`), so any EA restart silently
   disarms every symbol, and the 100-symbol cap rejects with only an Experts-log line. Added
   `AccountSnapshot.symbolBreakevenIntent`, recording what was ASKED FOR — this does **not** make the
   switch optimistic — so the two can be compared. Warns when **intent armed AND EA not armed AND the
   symbol still has open positions**; that third clause is the discriminator that keeps the normal
   one-shot path quiet, since a fired rule leaves nothing open. Stale entries are pruned on the next
   `BASKET_STATUS`. One-tap re-arm, **deliberately not auto-re-arming**: this rule closes positions,
   and silently resuming it after a restart while nobody is watching is exactly the destructive
   assumption `CLAUDE.md` warns against.

**Confirmed and load-bearing:** the app sends only `{symbol, enabled}` (no overrides passed from the
UI), so every *validation* rejection branch in `HandleSetSymbolBreakevenClose` is unreachable from
the app — the only reachable failures are the symbol cap and a restart. That is why (3) needed **no
new wire message**; comparing intent against EA-reported state covers both, and a test pins the
payload shape so it stays true.

`deskcheck.py`'s three known false positives only (baseline-compared against `HEAD`, byte-identical);
`flutter analyze` clean; **505 bridge tests**; **+38 Flutter tests** across a widget-free
`symbol_breakeven_intent_test.dart` (notifier layer), an extended
`symbol_breakeven_calculator_test.dart` (including the trader's real numbers), and the reworked
`pair_averages_section_test.dart`. Local full-suite failures were baseline-compared against `HEAD`
and are identical — the 8 files affected by the Flutter 3.47 vs CI 3.35.5 `ListTile` assertion, none
of them touched here.

Also fixed in passing: `vps_bridge/src/schemas/types.ts`'s `EaConfigPayload` was missing the
`killSwitch` group entirely, though the EA emits it and the app parses it — the same inert-but-
misleading drift already fixed once on `SetEaConfigPayload`.

**EA change (the `EA_CONFIG` defaults report): needs a recompile and redeploy.** Everything else is
app-only. Until the EA is updated the preview degrades to its qualitative note, so nothing shows a
wrong number in the meantime.

---

## Phase 24 — Track the EA's live drawdown ceiling on the risk budget, not a static setting (bridge only) — **done**

Trader report: *"Drawdown in dashboard and other places is still 10% and not up to date."* They
had changed the account's max-drawdown ceiling from Settings → EA Tuning → Kill Switch, and the
chart screen's "SAFETY: n% MAX DRAWDOWN" badge updated correctly — but the Dashboard drawdown ring,
its "used x% of y%" nudge, the Execution tab's "Drawdown Left" badge, the recommendation card's
drawdown chip, and the AI Assistant's own risk numbers all kept showing the old value.

Not a caching bug — two genuinely independent numbers this codebase had never wired together:

1. **The EA's own live ceiling** — `g_maxDrawdownPercent` (`mt5_ea/BridgeEA.mq5`), settable at
   runtime via `SET_EA_CONFIG`'s `killSwitch.maxDrawdownPercent` (`KillSwitchTuningSection`,
   `android_app/lib/features/settings/widgets/ea_tuning_section.dart`), reported back on every
   `EA_CONFIG` as `killSwitch.effective.maxDrawdownPercent`. The number that actually trips the
   kill-switch.
2. **The bridge's own static config** — `config.risk.maxAccountDrawdownPercent`
   (`vps_bridge/src/config.ts`, env var `MAX_ACCOUNT_DRAWDOWN_PERCENT`, default 20), read once at
   process start and never touched again. `strategyRecommender.ts`'s `computeRiskBudget()` used
   only this to build the `risk` block riding on every `REGIME_SNAPSHOT`.

Only `smart_analysis_panel.dart`'s SAFETY badge read source (1) (it goes straight off
`eaConfig.killSwitchEffective`, never through `REGIME_SNAPSHOT`). Every other drawdown-percent
display in the app read `strategyRecommendation.risk`, i.e. source (2) — confirmed there was **no
code path at all** letting a `SET_EA_CONFIG` reach `computeRiskBudget()`.
`vps_bridge/.env.example`'s own comment already named this a manual "keep it in step by hand"
burden; this phase makes the syncing automatic instead.

**Fix, bridge-side only, single point of truth.** The bridge already caches every account's latest
`EA_CONFIG` for replay (`wsServer.ts`'s `lastEaConfigByAccount`). A new standalone function,
`extractLiveMaxDrawdownPercent(cachedEaConfig: unknown)`, pulls
`killSwitch.effective.maxDrawdownPercent` out of that cache defensively (missing/non-numeric ->
`undefined`) — module-level rather than a class method specifically so it's unit-testable against
plain JSON fixtures without constructing a real `WsServer`, matching this codebase's existing
stance that a full `WsServer` is never spun up in tests. `sendRegimeSnapshot` passes the result
into `recommendStrategy` as a new `maxAccountDrawdownPercentOverride`, which `computeRiskBudget`
prefers over the static config default when present and a sane positive number (fail-open
otherwise, same stance every other guard in that file already takes). No Flutter/Dart change was
needed anywhere — every consuming widget already read the correct `strategyRecommendation.risk`
field; they get the right number automatically once the bridge computes it, avoiding the
client-side-recompute class of bug this roadmap already recorded once (the Assistant briefly
showing negative drawdown headroom from redoing `max - used` locally instead of trusting the
bridge's already-clamped `remainingDrawdownPercent`).

Deliberately untouched: `EmergencyHaltStatus.maxDrawdownPercent` (the frozen snapshot
`safety_lockout_banner.dart`/`_TradingHaltedOverlay` show on an actual trip) already comes straight
from the EA at trip time and was never part of this drift. No new wire message —
`REGIME_SNAPSHOT`'s existing `risk` block is reused as-is, only the number the bridge puts in it
changes.

Also fixed in passing: `vps_bridge/README.md` still said "the 10% hard account ceiling" — stale
prose left over from before a past commit raised the real default to 20%.

`tsc --noEmit` clean; **526 bridge tests** (was 505: `strategyRecommender.test.ts` gained an
override describe block — sane override wins, undefined/non-finite/`<=0` fall back to config
default; a new `extractLiveMaxDrawdownPercent.test.ts` covers the extraction directly, including a
live-adjusted `.effective` differing from the compiled `.seed`, and ten shapes of malformed input
returning `undefined` rather than throwing). No app-side test changes needed:
`dashboard_tab_test.dart`'s `emitRegimeSnapshot`-driven ring tests construct the `REGIME_SNAPSHOT`
payload directly, so they exercise `dashboard_tab.dart`'s reading of it either way, unaffected by
which number the bridge itself computes; `execution_tab_test.dart`'s one relevant test only checks
the no-connection default state.

**Bridge-only change: needs a redeploy of `vps_bridge` before it takes effect.** No EA recompile,
no APK rebuild.

---

### Phase 25 — Enforced MQL5 desk-check in CI

Full plan and investigation: `docs/MQL5_DESKCHECK_PLAN.md`. `mt5_ea/` is the only component that
touches real money and the only one with zero CI. `deskcheck.py` existed to gate it and never had,
because it failed on this repo's own tree — three `StringFormat` arity mismatches that this
document's own review notes (above, and at several points below) misdiagnosed as `? :` ternaries
being double-counted.

**The real bug:** the format-arity scan ran over raw source, so a `//` comment sitting between two
`StringFormat` arguments had its own commas parsed as argument separators. `BuildAccountInfoJson`
(`BridgeEA.mq5`) lost a real argument into a comment fragment in the process — the checker was not
just over-counting, it was mis-parsing, which cuts the other way too: a comment carrying exactly
one comma can mask a genuinely missing argument.

**Fix:** `strip_comments()` strips `//`/`/* */` comments while preserving string/char literals
(unlike the existing `strip()`, which needs literals gone for brace/paren balance) and preserves
newlines inside block comments so line numbers stay accurate. The arity scan now runs over
`strip_comments(src)`. The tree goes from 3 reported failures to 0.

**Also landed in this phase:**
- Brace/paren balance now tracks the line of each unmatched opener and reports it, instead of a
  bare count mismatch.
- Four new low-false-positive invariant checks, all scanning comment-stripped source: `ZeroMemory`
  called on every local `MqlTradeRequest`/`MqlTradeResult`; `OrderSendAsync`/`OrderSend`/
  `OrderCheck`'s return value consumed; series/indicator `Copy*` return value consumed; an
  indicator handle checked against `INVALID_HANDLE`. All four come back clean against the current
  tree — they fix no existing bug, they are regression guards introduced while the baseline is
  clean.
- `deskcheck.py` refactored so each check is an importable function; `test_deskcheck.py` (stdlib
  `unittest`, 27 cases) tests the checker itself, including a regression fixture for the
  comment-comma bug and a test that reproduces the pre-fix failure by running the same fixture
  through the raw-source path.
- `.github/workflows/mt5-ea-ci.yml`: runs `test_deskcheck.py` then `deskcheck.py` on
  `mt5_ea/**` changes, gating (no `continue-on-error`) — it is a lint, not a build, and says so in
  its own `name:`.

**No `.mq5`/`.mqh` source changes** — the EA had no violations to fix. No `#property version` bump:
nothing under `mt5_ea/scripts/` or `.github/` ships to a terminal, so the deployed EA is
byte-identical.

`python3 mt5_ea/scripts/test_deskcheck.py` — 27 passing. `python3 mt5_ea/scripts/deskcheck.py
mt5_ea/*.mqh mt5_ea/*.mq5` → `DESK-CHECK CLEAN`, exit 0 (was `DESK-CHECK FAILED`, exit 1, before
this phase). `vps_bridge` and `android_app` untouched; bridge test count unaffected.

---

## Verification

Per phase, before its commit:

```bash
cd /home/user/MetaTraderX/vps_bridge  && npm run build && npm test
cd /home/user/MetaTraderX/android_app && flutter analyze && flutter test
```

`flutter` is not on PATH — use `/root/flutter-sdk/flutter/bin`. Green baseline to hold or beat:
**755 Flutter tests, 444 bridge tests, `flutter analyze` clean, `tsc --noEmit` clean** — measured at
the start of Phase 8; this footer previously still quoted the pre-Phase-5 figures (671/387) while the
status board above had the current ones. Phases 3, 4a and 5c re-run the MQL5 desk-check (brace/paren
balance + `StringFormat`/`PrintFormat` arity).

One commit per phase on `claude/trade-manager-ecosystem-ydk7np`, pushed with retry-with-backoff.
READMEs updated **inside** the phase that changes behaviour, not batched at the end.

**Cannot be verified here — flagged, not skipped.** No Android SDK/emulator and no MT5 terminal
(`android_app/README.md:220` already says so for the keep-alive service). Needs a demo account and a
real device: that the breakeven auto-close actually closes at or above zero on a forex, a metal and a
crypto symbol; that the buffer defaults are sane rather than merely plausible; that per-side SL/TP
hits only the intended side; that notifications actually post and don't storm; and the PANIC dialog's
ergonomics under real conditions.

## Risks

- **Phase 3 closes positions automatically** — the sharpest thing here. Mitigated by snapshot-at-arm
  buffer, one-shot arming, per-symbol blast radius, reuse of proven submit paths, and copy that
  refuses to promise a guarantee it cannot keep.
- **Buffer defaults are unvalidated** until demo-tested. Called out rather than presented as settled.
- **Phase 4 alerts are only as reliable as the app being open.** Chosen deliberately; the mitigation
  is disclosure at rule-creation time (4d), not a technical fix. If this proves annoying in practice,
  bridge-side evaluation with queued delivery is the upgrade path and the EA work in 4a already
  supports it.
- **Alert storms** are the main new-user failure mode — mitigated by edge-triggering, re-arm-on-clear
  and cooldowns, all pinned by tests.
- **Phase 4a touches the regime engine**, which currently gates grid deployment
  (`MARKET_REGIME_TRENDING`). Keeping `smaSlopePips` absolute and adding `direction` alongside is what
  keeps that gate's behaviour byte-identical.
- **Phase 1 touches an emergency path** — the lockout bypass must survive; tests pin both halves.
- **Phase 7a is the largest churn** — pure move, existing tests as the net, runs last.
- **Finding E (accessibility) is deliberately unscheduled** — recorded so it survives this plan.

---

## Phase 17 — Assistant analysis: read-only lookups + conversation memory — **done**

Phase 16's assistant could only restate a 12-field snapshot, so it could not answer "what lost me
money this week?" or "where is price in the structure?" even though the bridge already held that data.

**Decision: tools run in the bridge, not the EA, and stay read-only by construction.** The model may
request lookups (`vps_bridge/src/assistant/tools.ts`) that read the per-account caches and the trade
journal through an `AssistantDataSource` interface exposing nothing else — the "cannot act" guarantee
moved from "the provider returns only text" to "no tool can reach a trade path". No tool takes an
account id; outputs are field allow-lists; inputs are validated. Cost is bounded by
`ASSISTANT_MAX_TOOL_ROUNDS` / `ASSISTANT_TOTAL_TIMEOUT_MS`. Totals (win rate, profit factor, by
symbol/day) are computed in code (`historySummary.ts`), not by the model.

**Memory stays app-side**: `Q_ASSISTANT.history` (≤ 6 answered turns), keeping the bridge stateless.
`ASSISTANT_RESPONSE.toolsUsed` drives a "Looked at: …" line under each answer, and the data-sharing
note now says lookup results go to the provider too. Wire change is additive and optional (bridge
1.28.0, app 2.47.0); the EA is untouched.

**Not built, flagged**: raw OHLC/candle analysis (the EA broadcasts computed readings only — a real
candle feed needs a new EA message and its own review); per-symbol regime/structure for symbols other
than the EA's chart symbol (the bridge caches one reading per account); streaming.

---

## Phase 26 — GUI feel pass: alive, steady, sure (app only)

A "surprise me" GUI request. The design system was already mature (tokens, five designs,
ornaments, blocks), so this pass is about feel rather than looks: what a trader notices on every
screen. No wire, schema, EA, bridge or risk-guard change anywhere in it.

### 26a — Feel: haptics vocabulary and live P&L flash — **done**

There was one `HapticFeedback` call in all of `lib/`, and no figure ever moved: P&L updated
silently at about 1 Hz.

- `core/feedback/app_haptics.dart`: four meanings (`selection` / `tap` / `commit` / `alarm`),
  table in `docs/DESIGN_SYSTEM.md` §1c. The destructive pulse lives inside
  `confirmDestructiveAction`, so every close/nuke/cancel control and PANIC get it through the
  helper they already have to use; cancelling is silent.
- `widgets/live_flash.dart`: a one-shot tint behind a P&L figure that moved, positive or negative
  by direction, fading over `AppMotion.flash`. Never on the first reading, an unchanged or
  unknown value, or a different `identity` (a reused row, a switched account). Opacity only,
  behind a `RepaintBoundary`, zero layout cost. Applied to P&L only.
- `PnlText` uses tabular figures by default. The classic hero's equity cross-fade is laid out from
  the start edge, so it no longer hops sideways when the digit count changes. The theme switch
  runs on `AppMotion.themeSwitch` (the token existed; nothing used it).

### 26b — Steady shell: nothing jumps, nothing resets, nothing pretends — **done**

- **Tabs.** A tapped destination now jumps and fades in (fade-through); it used to slide through
  every page in between, flickering the AppBar title through them and building/disposing each
  (the Execution ticket subscribed and unsubscribed its symbol on the way past). Swipes still
  slide. The current item shows its filled icon; Positions carries an open-positions badge
  (leaf Consumer, brand colour, spoken as "N open positions"); PANIC wears `negative`.
- **What survives a tab switch** (`docs/DESIGN_SYSTEM.md` §1c). The PageView keeps only the
  visible page. Execution is kept alive in Manual mode only: the ticket watches narrowly, while
  each strategy form watches the whole dashboard state and would rebuild on every tick off
  screen -- those keep their mode, not their fields. The ticket re-subscribes its symbol on every
  return, because `DashboardNotifier._watchedSymbols` is a plain set that a closing Scale-in or
  Modify-grid sheet empties for everyone. Scroll offsets, open sections/groups and Positions'
  search/filter/sort live in the route's PageStorage under explicit identifiers
  (`widgets/view_memory.dart`). The first cut used `PageStorageKey`s and failed the suite: a
  nested GridView inside a keyed section read the section's `bool` as its scroll offset.
- **Connection banner.** One strip, every tab: reconnecting / offline (Retry) / bridge not
  answering (Reconnect) / terminal not reporting. Suppressed for the plain states on the
  Dashboard while its pill says the same. `telemetryStale` and a stale single account were
  invisible before.
- **Toasts** are the theme's raised surface with a status icon and an accent hairline instead
  of a solid green/red fill (white on the dark theme's green was ~2.5:1). Refusals stay 6 s with
  a close icon (`closeIconColor` set in the theme; M3's default all but vanished in light).
- **Pull to refresh** on the Dashboard: retry / force a fresh socket / re-ask the risk reading,
  by link state.

### 26c — Sure ticket: the order ticket says exactly what it will send — **done**

- **One order per tap.** `_submitting` was true for one synchronous span, so BUY re-enabled
  while the strip still said "Sending..." and a second tap sent a second order (a new orderId,
  so bridge 1.29's msgId dedup does not apply). The button now reads "Sending…" and stays
  disabled until the order's first TRADE_UPDATE or a rejection, or for 10 s, after which the
  strip says to check Positions before sending again.
- **The SL/TP box sends only what it shows.** `_syncPipsFromPrice` returned early for an empty,
  unparseable or wrong-side price and kept the last canonical distance -- and typing passes
  through valid intermediate prices, so the ticket could send a different stop from the one on
  screen. Those cases now clear the distance and report a reason; the ticket refuses to send.
  The only behaviour change on a trading path in Phase 26, and it only ever refuses.
- **"Indicative"** (flagged out of scope in Phase 18) is fixed without a periodic clock: each
  tick arms one one-shot timer for the moment it would go stale. The quote row now wraps --
  with the label actually showing, it overflowed narrow screens.
- **The risk preview** passes `remainingDrawdownPercent` like the readout and the send, so under
  the cap it no longer quotes a larger position than the one that goes out.
- **Decimal comma** read as a point in every numeric field (`decimalInputFormatters`, plus the
  Quick trade card's own filter), so "1,0850" no longer becomes "10850".
- Finishing touches: Positions' empty state offers "Open a trade"; manual-order groups title as
  `#9f8e7d` instead of a 32-hex nonce (`shortGroupLabel`; short ids unchanged); an Assistant
  question in flight when the connection drops resolves as failed (Retry) instead of "Thinking…"
  forever, and answers have a Copy button; counts are pluralised ("1 event", "1 pair").

**Cannot be verified here** -- needs a real phone and a demo account: the feel of the haptics and
the flash cadence, the fade-through, the banner through an actual drop (airplane mode) and a
stopped terminal, and the in-flight button and wrong-side refusal against a live EA.


## Phase 18 — Assistant proposes EA settings changes — **done (Phase 1)**

Supersedes the "no action capability" line of Phase 16 for EA *settings* only (plan:
`docs/AI_ASSISTANT_SETTINGS_PLAN.md`). The assistant still cannot place, close or cancel anything. With the
opt-in flag `assistantSettingsChanges`, a strict on-device parser and the bridge's `propose_settings_change`
tool produce *proposals* (data). The app renders a confirm card from the payload and, only after Apply +
the Settings screen's gates, sends the normal signed command. Bridge 1.32.0, app 2.57.0; no EA change.
Follow-ups: app support for the remaining bridge-allowed commands (basket target/trail, time exit, symbol
breakeven, other `SET_EA_CONFIG` groups) via shared confirm dialogs; Phase 2 modes (Auto SL pips, Auto TP
R-multiple, per-symbol guards).
