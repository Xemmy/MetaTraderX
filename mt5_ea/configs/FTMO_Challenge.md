# FTMO / prop-firm preset -- spec

Preset file: `FTMO_Challenge.set`. Loaded via BridgeEA's Expert Advisor properties ->
Inputs tab -> Load. Partial preset -- see that file's header for which inputs it leaves
untouched.

Written for FTMO specifically (its Challenge/Verification and funded phases share the
same drawdown mechanics as of this writing), but the same reasoning applies to any
prop-firm program with a **daily** drawdown rule -- MyForexFunds/The5ers/FundedNext-style
firms differ mainly in the percentage and the reset time, not the shape of the problem
below.

## Read this before trading a real challenge on it

**`InpMaxAccountDrawdownPercent` is not FTMO's daily drawdown rule, and this preset does
not claim to enforce that rule.** They are different shapes of guard:

| | This EA's `InpMaxAccountDrawdownPercent` | FTMO's daily drawdown |
|---|---|---|
| Measured from | `g_peakEquity`, the highest `ACCOUNT_EQUITY` seen since the EA last started (or since `RESET_SAFETY_LOCKOUT`) | Balance (or balance/equity, whichever is lower, depending on the specific FTMO account type) as of that trading day's server-midnight snapshot |
| Resets | Never on its own -- only an EA restart or an explicit `RESET_SAFETY_LOCKOUT` re-seeds the peak | Every day at server midnight |
| Scope of "trip" | Freezes or closes this account's positions (see below) | Breaches the challenge; FTMO's own systems decide the consequence, not this EA |

Because the EA's guard never resets on its own, running it for several days without a
restart makes it a **cumulative** high-water-mark guard, not a daily one -- it can trip on
a slow multi-day bleed that no single trading day's FTMO drawdown would have caught, and
conversely it does **not** know when FTMO's own daily window rolls over, so it cannot
guarantee it fires before FTMO's own daily limit does on a fast single-day move that
starts from a fresh intraday peak.

`InpMaxAccountDrawdownPercent=4.0` (vs. FTMO's typical 5% daily limit) is chosen to trip
with margin *inside* a single bad day, on the reasoning that a peak-equity guard with no
reset needs to be tighter than the rule it's approximating, not equal to it. It is a
safety margin, not a guarantee -- verify the actual limit and reset time on your specific
FTMO account, and treat this EA's kill-switch as a second line of defense, not a
replacement for watching FTMO's own dashboard.

**If you want the EA's peak to approximate a daily reset**, schedule `RESET_SAFETY_LOCKOUT`
(from the app, or a cron/Task Scheduler hitting the bridge) once per day at the same server
time FTMO resets. Understand what that command actually does first: it clears the halt
latch **and re-seeds `g_peakEquity` from current equity** -- not from that day's opening
balance -- so if you're already up on the day when it fires, that gain becomes the new
peak and a subsequent slide back to today's *starting* balance would not trip the guard
even though FTMO would already be measuring a loss from its own snapshot. This is an
approximation, not a substitute for reading `docs/DRAWDOWN_AND_LOTCAP_PLAN.md` and FTMO's
own rules together before relying on it.

## What trips, and what happens

`CheckEquityKillSwitch()` runs every tick. Once equity falls more than 4% below
`g_peakEquity`:

1. Every pending order in scope is cancelled (`CancelAllPendingOrders`).
2. Every open position in scope is either hedged (opposite-side, same volume, freezing
   its P&L) or closed outright, position by position (`HedgeOrCloseAllOwnedPositions`).
3. `EMERGENCY_HALT` is broadcast to the app; trading stays latched off until you send
   `RESET_SAFETY_LOCKOUT`.

**Scope is set by `InpKillSwitchIncludesManual=true`** in this preset -- the single most
important line in it. FTMO's drawdown rule is measured on the *whole account's* equity,
not on which magic number a position carries. The shipped EA default (`false`) only
protects this EA's own positions; left at that default on a challenge account, a large
hand-opened loss would blow FTMO's real limit while the EA's own kill-switch stayed
blind to it, because it was never watching that trade in the first place. This preset
turns scope to the whole account so the guard actually matches what FTMO is measuring.

**`InpKillSwitchPreferHedge=true`** (shipped default, kept): on trip, the EA opens an
opposite-side freeze hedge instead of closing outright, wherever the account is in
hedging mode and a freeze is possible. This is the "handle open positions by hand" half
of the brief -- the kill-switch's job is to stop the bleeding immediately, not to decide
your next move. A frozen pair sits at roughly the P&L it had the instant the guard
tripped; you review the account and close both legs yourself (or ask the app to) once
you've decided what to do, rather than the EA crystallizing the loss and potentially
re-entering unattended. If you would rather the trip go flat immediately with nothing
left to unwind, set this to `false` instead -- that is a legitimate alternative reading
of the same brief; the tradeoff is documented in `BridgeEA.mq5`'s own comment above the
input (closing "crystallizes the loss at the worst possible instant").

## Everything else in the preset exists to keep nothing else running unattended

`InpAutoStrategyActiveDefault=false` -- no strategy trades on its own; every order is one
you or an explicit app command asked for.

`InpBasketTargetEnabledDefault` / `InpBasketEquityTrailEnabledDefault` /
`InpTimeExitEnabledDefault` / `InpGlobalBEEnabledDefault` / `InpGridBEEnabled` -- all
`false`. None of these auto-close or auto-adjust a position at startup; you arm any of
them from the app, per position or per session, when you've actually decided you want
that automation for that trade. This is the literal implementation of "handle open
positions by hand": nothing manages an exit unless you turned it on.

`InpManageManualPositions=true` -- the one place this preset widens rather than narrows
scope, and for a specific reason: with Auto-Strategy off, you are expected to open most
entries by hand directly in the terminal. This flag lets the app's basket-wide commands
(Close All, `NUKE_ALL`, `MODIFY_SL_TP`'s account-wide scope, Global Basket Breakeven) also
reach those hand-opened trades, so you keep one working "flatten everything" control from
the app instead of it silently skipping the majority of what's actually open.
`InpManageForeignPositions` is left at its default `false` regardless -- there should be
no other EA running on a challenge account to begin with.

`InpMaxLotCap=5.0` -- tightened from the shipped 30.0. A single oversized fill is the
fastest way to consume a daily drawdown limit that resets in hours; resize this to your
actual challenge account's equity and instrument mix before trading live.

`InpRescueMaxLossMoney=20.0` / `InpRescueMaxMarginFraction=0.25` -- only take effect if
you send `RESCUE_HEDGE` from the app; tightened from the shipped 50.0 / 0.5 so a rescue's
own hedging costs can't become a second drawdown event stacked on the first.

`InpProfitCycleMaxScalpLoss=20.0` -- only takes effect if you start Profit Cycle from the
app; same reasoning, tightened from the shipped 50.0. Profit Cycle is explicitly
unattended scalping (`ProfitCycle.mqh`'s own header), so its own worst case needs to stay
small relative to the daily limit above.

## What this preset deliberately does not touch

Strategy-specific tuning (Strategy X Grid, Z-VWAP, Envelopes, Trend, Averaging
Ladder/Martingale, the Multi-Timeframe Structure engine, Market Regime detection) is left
at `BridgeEA.mq5`'s compiled defaults. None of those strategies trade on their own --
each is armed by an explicit `DEPLOY_STRATEGY_*` command from the app, so their own risk
parameters (`totalRiskPercent`, `outerSL`, etc.) are set per-deploy at that point, not by
this file. If you plan to run one of them on a challenge account, review that strategy's
own section of `mt5_ea/README.md` and size its per-deploy risk the same way you sized
`InpMaxLotCap` above.

## Loading it

1. Attach `BridgeEA` to a chart (see `mt5_ea/README.md`'s Setup section).
2. Right-click the chart -> Expert Advisors -> Properties (or double-click the EA in
   Navigator before attaching).
3. Inputs tab -> Load... -> select `mt5_ea/configs/FTMO_Challenge.set`.
4. Confirm every input in this document, especially `InpMaxLotCap`, matches your actual
   account size before enabling Algo Trading.
