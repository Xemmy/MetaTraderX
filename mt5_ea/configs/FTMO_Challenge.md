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

**`InpKillSwitchBaseline=1` (`KS_BASE_DAY_START`) -- what the 4% is measured from.** With the
default (`0`, `KS_BASE_PEAK`) the 4% is taken from the session's equity high-water mark, which
ratchets up with every unrealized gain: a run-up first and a pullback after trips the guard at a
dollar loss well beyond 4% of the day's starting balance. This preset sets `1`: the base is
max(balance, equity) captured at each server-day rollover, then raised to the latest *balance*
whenever realized profit lifts it (closed losses never lower it; floating profit never moves it).
The floor is `base * (1 - 4%)`, so it trails the day's realized gains and resets every server day.
The base is stored in terminal global variables (`MTX_KS_BASE_<login>` / `MTX_KS_DAY_<login>`), so
an EA restart, recompile or timeframe change the same server day restores it instead of moving the
floor. Re-seeding and raising are skipped while a halt is latched. Trade-off: realized profit
tightens the guard in dollar terms, stricter than FTMO's own fixed-from-snapshot rule. The table
below describes the `0` (peak) mode; the rollover is broker server time, not FTMO's CE(S)T
midnight -- check the two align on your broker.

**In peak mode (`0`), `InpMaxAccountDrawdownPercent` is not FTMO's daily drawdown rule.** They are different shapes of guard:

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

## Virtual SL/TP (`InpVirtualSlTpEnabled=true`)

The one line in this preset that changes *where* stops live. With it on, the SL/TP of hand-opened
positions and of app-placed (`EXECUTE_ORDER`) legs are held **inside the EA** rather than sent to
the broker, so nothing is drawn on the MT5 chart and the trail / breakeven / FIBL / Manual Risk and
TP Guard adjustments stop being trade-server modify requests -- the repeated-modify pattern that
reads as hyperactive trading. The levels are shown and edited in the app (Positions, with a
"virtual" marker); the EA compares them with the live quote every 100 ms and closes the position
itself when one is reached. Grid, Rescue and kill-switch legs are not affected and keep their
broker-side stops. Full mechanics: `mt5_ea/README.md`, "Virtual SL/TP".

**The trade-off you are accepting:**

- **No broker-side stop.** If the MT5 terminal or the VPS is down, a position has no stop at all;
  the EA's own equity kill-switch is down with it. Run on a stable VPS and keep the app's
  connection alert on.
- **Market-close fills.** A virtual stop is a market order sent when price touches the level, so
  in a gap or a fast move it can fill worse than a resting broker stop would.
- **Positions that already have a broker SL/TP** keep it until you edit a level on them.
- Switching the feature off later does **not** hand open positions' levels back to the broker --
  levels already held stay enforced by the EA until the position closes.

If you want the broker to hold the stops (for outage protection) set `InpVirtualSlTpEnabled=false`
here, or turn it off from the app's Settings -> EA Tuning.

## What this preset deliberately does not touch

Strategy-specific tuning (Strategy X Grid, Z-VWAP, the Multi-Timeframe Structure engine, Market Regime detection) is left
at `BridgeEA.mq5`'s compiled defaults. None of those strategies trade on their own --
each is armed by an explicit `DEPLOY_STRATEGY_*` command from the app, so their own risk
parameters (`totalRiskPercent`, `outerSL`, etc.) are set per-deploy at that point, not by
this file. If you plan to run one of them on a challenge account, review that strategy's
own section of `mt5_ea/README.md` and size its per-deploy risk the same way you sized
`InpMaxLotCap` above.

Strategy N Night Scalp and Strategy S Swing (EA 4.00) are also left at their `InpNs*` /
`InpSw*` defaults and also need an explicit deploy, but **once deployed they keep trading on
their own, across EA restarts, until stopped** from the app's Dashboard
(`STOP_STRATEGY_DEPLOY`). On a challenge, keep their per-trade risk well under the daily loss
limit: Night Scalp can fire up to `maxTradesPerSession` times a night.

## Loading it

1. Attach `BridgeEA` to a chart (see `mt5_ea/README.md`'s Setup section).
2. Right-click the chart -> Expert Advisors -> Properties (or double-click the EA in
   Navigator before attaching).
3. Inputs tab -> Load... -> select `mt5_ea/configs/FTMO_Challenge.set`.
4. Confirm every input in this document, especially `InpMaxLotCap`, matches your actual
   account size before enabling Algo Trading.
