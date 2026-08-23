# EA risk settings review + configurable drawdown ceiling and lot cap

> **Status: IMPLEMENTED.** Bridge, app and EA all landed (vps_bridge 0.3.1,
> android_app 1.1.0+3, mt5_ea BridgeEA.mq5 2.00). The EA-side magic-number/
> position-count investigation this doc flagged as the riskiest item
> concluded the existing tranche/pending-submit/execution-trace tracking
> already tolerates multiple tickets per magic (array-keyed, not single-slot
> maps) and `ArmFIBL` is idempotent per leg -- splitting needed no bookkeeping
> changes beyond `SplitVolumeForBroker`, a new function scoped to
> `OpenTrancheGroup` alone (`NormalizeVolume` itself, shared by ~15 other call
> sites, is unchanged).
>
> **App and bridge halves since verified by real CI**, not just container
> review: `android-apk.yml` built the release APK and ran `flutter analyze`/
> `flutter test` clean on the app commit (`80bff9b5`), and `vps-bridge-ci.yml`
> passed on both. Current branch `HEAD` remains green end to end (see
> `docs/NEWS_FEED_PLAN.md`'s status header for the fullest recent run: 1125/1125
> Flutter tests, 619 bridge tests).
>
> **The EA half is still not compiled or demo-tested** -- MetaEditor is
> unavailable in CI and this container, so `BridgeEA.mq5`'s `SplitVolumeForBroker`
> and the widened drawdown/lot-cap bounds have never been built. Phase 25's
> `deskcheck.py` (`docs/MQL5_DESKCHECK_PLAN.md`) now lints this file clean on
> every push, but a desk-check is a source-text lint, not a compile, and cannot
> substitute for one. MetaEditor compile and the three demo checks below are
> still outstanding; do those before relying on this in a live/demo account.
> Line references below were accurate when written -- re-confirm before relying
> on any one of them.

## Context

Two things prompted this: a review of the EA's settings and defaults, and a request to make the
max-drawdown ceiling trader-settable with a **default of 80%, a minimum of 1 when set, and 0
meaning "ignore it"**. Follow-on decisions extended it to the lot cap and to broker-max order
splitting.

**The drawdown ceiling is already trader-settable** — as EA input `InpMaxAccountDrawdownPercent`
*and* live from the app via `SET_EA_CONFIG` → `killSwitch.maxDrawdownPercent`, with the full
seed/effective/bounds/requestId settlement pattern already built. What actually changes is the
**bound, the default, and the addition of a disabled state.**

### What this changes about safety — stated once, plainly

`BridgeEA.mq5:224-231` records that this ceiling was a hardcoded 10%, became an input "at the
trader's explicit request", and kept its safety intent through a hard bound — *"The bound itself
is deliberately still not an input — that is the part that must stay non-negotiable."* This plan
overrides that decision at the account owner's direction.

Concretely: at 80% the kill-switch fires only after equity falls to a fifth of peak, and
recovering an 80% drawdown needs a **400% gain** to reach breakeven (25% needs 33%, 50% needs
100%). At 0 there is no autonomous drawdown protection at all, and that is reachable from the
phone. Separately, `InpMaxLotCap` 5.0 → 30.0 is a 6× increase in maximum position size per
order, and with drawdown-based sizing limits off, computed sizes can get substantially larger
than anything this system has placed before. These are the owner's calls; they are recorded here
so the trade-off is explicit rather than implied.

### Decisions locked

| Topic | Decision |
|---|---|
| Drawdown default | **80%** |
| Drawdown bounds | **0 (disabled), or 1–99** |
| Scope | **Both** the EA kill-switch and the bridge's own drawdown guard, aligned |
| Sizing when disabled | **Uncapped** — drawdown-based lot trimming stops entirely |
| Display when disabled | **Explicit warning state**, not a zero or a blank |
| `InpMaxLotCap` | **Default 30.0**, and **0 = unlimited** (same convention) |
| Oversized orders | **Split EA-side**, one wire message |
| Who may disable | **App too** — schema minimum drops from 1 to 0 |

---

## Settings review — what exists today

~130 `input`s across 12 groups in `BridgeEA.mq5` plus 10 more across the strategy headers
(`RescueHedge`, `StrategyXGrid`, `StrategyZ_VWAP`, `StrategyEnvelopes`, `StrategyTrend`,
`ProfitCycle`, `MarketRegimeAnalyzer`, `MtfStructureAnalyzer`, `BasketManager`). The
risk-relevant ones:

| Input | File | Default | Enforcement |
|---|---|---|---|
| `InpMaxAccountDrawdownPercent` | `BridgeEA.mq5:238` | 20.0 | clamped `[1,25]` → `g_maxDrawdownPercent` |
| `InpMaxLotCap` | `BridgeEA.mq5:218` | 5.0 | `MathMin(riskInput, cap)` at `:2473`, before broker max |
| `InpKillSwitchPreferHedge` | `BridgeEA.mq5:248` | true | hedge vs close on trip |
| `InpKillSwitchIncludesManual` | `BridgeEA.mq5` | false | added recently; widens trip scope |
| `InpTotalVolume` | `StrategyXGrid.mqh:330` | 0.50 | staggered/TWAP total cap — **separate**, not in scope |
| `InpRescueMaxLossMoney` | `RescueHedge.mqh:202` | 50.0 | per-rescue abort; **0 already = disabled** |
| `InpProfitCycleMaxScalpLoss` | `ProfitCycle.mqh:84` | 50.0 | per-cycle; **0 already = disabled** |

Note two inputs already use "0 = disabled", as does the bridge's `maxDailyLossMoney`
(`config.ts:125-127`). **This plan follows that existing convention rather than inventing one.**

### Four distinct things are called "drawdown" — do not conflate them

| | Measures | Baseline | Action | Default |
|---|---|---|---|---|
| **A. EA kill-switch** | equity | **session peak equity** | cancel pendings, hedge/close all, latch halt | 20%, `[1,25]` |
| **B. Bridge `checkDrawdown`** | floating P&L | **balance** | reject new orders (`DRAWDOWN_LIMIT_EXCEEDED`) | 5% |
| **C. Recommender `usedDrawdownPercent`** | floating loss + realized 24h loss | balance | advisory / sizing budget | ceiling from A |
| **D. Bridge `maxDailyLossMoney`** | realized 24h loss (money) | — | reject new orders | 500 |

A and B are independent. At today's defaults **B blocks new orders at 5% floating loss long
before A's 20% ever fires** — which is why "both, aligned" was chosen. D is out of scope.

`g_peakEquity` resets on every EA restart (`BridgeEA.mq5:834-838`) and on `RESET_SAFETY_LOCKOUT`
(`:3662-3679`) — it is a **session** high-water mark, never persisted. Restarting on a drawn-down
account lowers the floor. That is pre-existing and deliberate; it just matters more at 80%.

---

## The "0 = ignore" landmine — the most important part of this plan

Setting the ceiling to 0 today does the **opposite** of ignoring it, in two independent ways.
Widening a bound without fixing both would be actively dangerous.

1. **Silently dishonest UI.** `vps_bridge/src/analysis/strategyRecommender.ts:211-216` accepts the
   EA's live ceiling only when `maxAccountDrawdownPercentOverride > 0`; a 0 is **discarded and
   replaced with `config.risk.maxAccountDrawdownPercent` (20)**. The app would display "20% max
   drawdown" while the EA enforced nothing.
2. **Every trade blocked.** `remainingDrawdownPercent = max(0, ceiling − used)` (`:228-231`)
   becomes 0, so `capLotsToRemainingDrawdown` (`risk_calculator.dart:159`) computes
   `budgetUsd = 0`, floors every order to **0 lots**, and the ticket shows *"No size fits the
   $0.00 drawdown budget left"* for every trade.

**The fix is to represent "disabled" as null/absent, never as the number 0**, past the point of
configuration. `capLotsToRemainingDrawdown` already returns unchanged when
`remainingDrawdownPercent == null` (`risk_calculator.dart:143`), so propagating null is both the
smallest change and the one that gets "uncapped sizing" for free.

Other sites that misreport a 0 ceiling and must be handled:

| Site | Today at 0 |
|---|---|
| `execution_tab.dart:182` | renders `Drawdown Left: 0.0% of 0%` |
| `recommendation_card.dart:159` | same |
| `smart_analysis_panel.dart:112` | `(percent ?? 20)` — 0 is non-null → `SAFETY: 0% MAX DRAWDOWN` |
| `strategy_recommendation.dart:58` | `?? 20` fallback |
| `execution_tab.dart:166` | hardcoded `20.0` fallback |
| `safety_lockout_banner.dart:68` | `newFloor = equity * (1 - pct/100)` → floor equals equity, re-arm trips instantly |

Guarded already (no change needed): `dashboard_tab.dart:369-370, 606`, `chart_geometry.dart:19-22`.

---

## Implementation

### 1. EA — drawdown ceiling (`mt5_ea/BridgeEA.mq5`, `RescueHedge.mqh`)

- `kMaxDrawdownPercentCeiling` 25.0 → **99.0** (`:237`); keep `kMinDrawdownPercent = 1.0`.
- `InpMaxAccountDrawdownPercent` 20.0 → **80.0** (`:238`), comment updated to `0 = off, else 1-99`.
- **OnInit clamp (`:843-853`) must special-case 0** — currently `if(g_maxDrawdownPercent < kMin)`
  raises 0 to 1. New rule: `0` passes through untouched as "disabled"; anything in `(0,1)` clamps
  up to 1; anything `>99` clamps to 99. Keep the loud warning `PrintFormat` on any clamp, and log
  disabled state distinctly ("equity kill-switch DISABLED").
- **`CheckEquityKillSwitch` must early-return when disabled**, before the peak ratchet and floor
  math (`:1438-1460`). Decide deliberately whether `g_peakEquity` keeps ratcheting while disabled
  — recommended **yes**, so re-enabling mid-session has a meaningful baseline.
- Rewrite the `:221-235` design comment to record the new bound and that 0 disables. Do not delete
  the history — amend it.
- **`SET_EA_CONFIG` clamp** (`RescueHedge.mqh:2215-2216`) needs the identical 0 special-case. Its
  own comment (`:2176-2178`) is right that "a schema is advice to a well-behaved client, not a
  safety boundary" — the EA must remain the final authority.
- **`EA_CONFIG` bounds broadcast** (`RescueHedge.mqh:2086-2088`) currently emits
  `{min:1.00,max:25.00}` and the app's edit dialog validates against it. Emitting `min:0` makes a
  naive slider offer 0–99 continuously, which misrepresents "0 or 1–99". Prefer keeping
  `min:1,max:99` in `bounds` and expressing disable as a **separate explicit affordance** in the
  UI (a toggle), so the numeric range stays honest.

### 2. Bridge — aligned guard + schema (`vps_bridge/src/`)

- `config.ts:114` `maxDrawdownPercent` (`MAX_DRAWDOWN_PERCENT`) 5 → **80**; treat `<= 0` as
  disabled, mirroring `maxDailyLossMoney` at `:125-127`.
- `config.ts` `maxAccountDrawdownPercent` (`MAX_ACCOUNT_DRAWDOWN_PERCENT`) 20 → **80** — the
  advisory fallback the recommender uses when the EA hasn't reported.
- `risk/drawdownGuard.ts:24-37` — early `return { allowed: true }` when the ceiling is disabled.
  Keep it non-overridable; do **not** add it to `overridableGuards.ts`.
- `schemas/setEaConfig.schema.ts:218` — `minimum: 1, maximum: 25` → **`minimum: 0, maximum: 99`**,
  with a doc comment stating 0 = disabled. This is what lets the app disable it.
- `analysis/strategyRecommender.ts:211-231` — accept 0 as a real value meaning disabled, and emit
  `remainingDrawdownPercent: null` (not 0) plus a flag such as `drawdownGuardDisabled: true`.
  `suggestedMaxRiskPercent` still floors at `maxGridRiskPercent` (15) — keep that.
- Update `REGIME_SNAPSHOT` types in `schemas/types.ts` for the nullable field.

### 3. App — honest disabled state (`android_app/lib/`)

- `strategy_recommendation.dart:56-63` — parse the disabled flag; stop defaulting the ceiling to
  20 when the wire explicitly says disabled.
- `capLotsToRemainingDrawdown` — **no change needed**; feeding it `null` yields uncapped sizing,
  which is the chosen behaviour.
- Replace the "Drawdown Left" chip content at `execution_tab.dart:179-184` and
  `recommendation_card.dart:156-160` with a **warning-styled "Kill-switch OFF"** state.
- `smart_analysis_panel.dart:105-112` — same treatment for the SAFETY badge; it reads
  `eaConfig.killSwitchEffective.maxDrawdownPercent` directly, so it must not render `0%`.
- `ea_tuning_section.dart:810-814` — bounds fallbacks `?? 1` / `?? 25` → `?? 1` / `?? 99`, and add
  an explicit **disable toggle** with a typed confirmation, matching the existing precedent for
  the widest Basket Command Scope. Draft/apply/settle flow at `:1018-1057` is unchanged.
- `safety_lockout_banner.dart:68` — handle a disabled ceiling so the re-arm dialog doesn't promise
  a floor equal to current equity.

### 4. EA — lot cap and broker-max splitting (`mt5_ea/BridgeEA.mq5`)

- `InpMaxLotCap` 5.0 → **30.0** (`:218`), and **0 = unlimited**. `:2473`'s
  `MathMin(riskInput, InpMaxLotCap)` must skip the cap entirely at 0.
- **Splitting.** `NormalizeVolume` (`:2970-2985`) currently *silently truncates* to
  `SYMBOL_VOLUME_MAX` — a 200-lot request on a 100-max broker becomes 100 and the remainder
  vanishes with no report. Replace truncation with a split: submit `ceil(v / maxV)` orders, each
  ≤ `SYMBOL_VOLUME_MAX`, remainder last.

> **Investigate before writing this.** Two things must be checked, and they are the reason this
> item carries the most risk in the plan:
> 1. **Magic-number bookkeeping.** Magics encode `InpMagicBase + groupId*10 + trancheIdx`. A split
>    produces several positions sharing one magic. Confirm the tranche tracking, TP1 cascade, and
>    `OnTradeTransaction` dispatch tolerate that — they may assume one position per magic.
> 2. **Position count multiplies.** Each order already fans into 3 tranches; a 3-way split becomes
>    **9 positions**. Check margin, `SYMBOL_VOLUME_LIMIT` (total open volume per symbol, distinct
>    from `VOLUME_MAX` per order), and any per-symbol position caps.
>
> Also note `executeOrder.schema.ts:19` bounds `volume` at `maximum: 100`. Sizes above 100 lots are
> rejected by the bridge **before** the EA can split them — raise it in the same change or the
> feature is unreachable from the app.

---

## Verification

| Component | Available |
|---|---|
| `vps_bridge/` | **Full.** `npm ci && npm run lint && npm run build && npm test` — baseline **526 tests / 36 files, all passing**. Add tests for: 0-disabled guard bypass, schema accepting 0 and 99 and rejecting 100, recommender emitting null rather than 0. |
| `android_app/` | **No local Flutter SDK.** CI (`flutter-ci.yml`, `android-apk.yml`) runs `flutter analyze` + `flutter test`. Add tests for null-vs-0 sizing and the disabled display state. |
| `mt5_ea/` | **None — no compiler, no CI.** MetaEditor compile + demo-account run required. |

**Sequence deliberately: bridge → app → EA.** Do the verifiable components first so any
regression surfaces where it can be caught, and leave the unverifiable MQL5 work last and
smallest.

**Demo checks before live:** (a) ceiling 80 — confirm the trip fires at 20% of peak, not 80%;
(b) ceiling 0 — confirm no trip, sizing uncapped, and the UI shows the warning state rather than
`0%` or a blocked ticket; (c) `InpMaxLotCap` 0 with a size above broker max — confirm the split
submits the full requested volume and every resulting position is tracked correctly.

**Versioning** (`CLAUDE.md`): bump `mt5_ea/BridgeEA.mq5` `#property version` — treat as **major**,
this changes enforced safety semantics; `vps_bridge/package.json` + `src/config.ts`'s
`BRIDGE_VERSION` in sync; `android_app/pubspec.yaml` incl. build number.

## Open risks

- **EA-side splitting is in the only component with no automated verification**, and it touches
  order execution. The magic-number question above should be settled before any code is written.
- **`InpMaxLotCap` 0 = unlimited plus disabled drawdown sizing removes both size backstops at
  once.** `InpTotalVolume` (0.50, staggered entries only) and the schema's `volume` bound are then
  the only remaining caps — and the latter is proposed for raising.
- **A restart reverts app-set overrides** to the input value (deliberate, `RescueHedge.mqh:250-257`).
  With the input default now 80, a restart lands on 80 rather than 20 — intended, but worth knowing.
- **Bounds live in three places** (EA consts, `setEaConfig.schema.ts`, app fallbacks) plus the
  EA_CONFIG broadcast. All must move together or an 80 write is rejected before reaching the EA.
