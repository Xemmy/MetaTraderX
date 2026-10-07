# Standard account preset -- spec

Preset file: `Standard_Account.set`. Loaded via BridgeEA's Expert Advisor properties ->
Inputs tab -> Load. Partial preset -- see that file's header for which inputs it leaves
untouched.

For a personal / non-prop-firm account: no third party is enforcing a daily drawdown
rule, so there is more room to let the EA's own automation run and to size the safety net
around your own risk tolerance rather than around beating an external clock. If this
account is actually a funded/challenge account, use `FTMO_Challenge.md` and
`FTMO_Challenge.set` instead -- the reasoning there does not transfer here.

## What differs from the FTMO preset, and why

`InpMaxAccountDrawdownPercent=20.0` (vs. FTMO's 4.0). This is still the same peak-equity
guard described in `FTMO_Challenge.md` -- it never resets on its own, only on an EA
restart or `RESET_SAFETY_LOCKOUT` -- but with no external daily rule to out-run, it exists
purely as a backstop against a runaway session on your own account, not to beat a third
party's clock. 20% is a starting point, not a recommendation specific to your risk
tolerance; tighten or loosen it the same way you would any max-drawdown setting.

`InpKillSwitchIncludesManual=false` (the shipped default, unlike the FTMO preset's
`true`). There is no external rule here that cares whether a losing trade was hand-opened
or EA-opened, so this preset leaves the autonomous kill-switch scoped to what the EA
itself placed -- the EA's automation gets an automatic guard, your manual trades are your
own call. Set it to `true` if you'd rather one drawdown guard cover the whole account
regardless of who opened what.

`InpManageManualPositions=false` (shipped default, unlike the FTMO preset's `true`). No
assumption here that you're opening most trades by hand -- if you also want the app's
basket-wide commands to reach hand-opened positions, turn this on the same way the FTMO
preset does, and read that preset's note on the tradeoff first.

`InpMaxLotCap=30.0` -- left at the shipped ceiling rather than tightened. This is a hard
lot cap, not a risk percentage, and 30.0 is already generous for most retail account
sizes; it exists as a backstop against a sizing bug, not as your primary risk control.
**Resize it to your own account equity before trading live** -- the number that's safe
for a $100k account is not safe for a $2k one.

`InpGlobalBEEnabledDefault=true` with `InpGlobalBEThresholdMoney=50.0` (the FTMO preset
leaves this `false`). With no external audit reason to keep every automation opt-in, this
preset arms Global Basket Breakeven at startup: once the whole basket's combined floating
profit reaches $50, every commandable position's stop sweeps to (fee-inclusive)
breakeven. Adjust the threshold to your typical position size, or set the enabled flag
back to `false` if you'd rather arm it manually per session the same way the FTMO preset
does.

`InpVirtualSlTpEnabled=false` (shipped default, unlike the FTMO preset's `true`). SL/TP stay on
the broker's server, so a stop still works if the terminal or VPS goes down. Turn it on from the
app's Settings -> EA Tuning if you would rather keep levels off the chart -- see "Virtual SL/TP" in
`mt5_ea/README.md` for the trade-offs.

## What stays the same as the FTMO preset, and why

`InpKillSwitchPreferHedge=true` -- on trip, freeze via an opposite-side hedge rather than
close outright, for the same reason given in `FTMO_Challenge.md`: closing crystallizes
the loss at the worst possible instant, while a freeze leaves the decision of what to do
next to you.

`InpAutoStrategyActiveDefault=false` -- no strategy trades unattended until you
explicitly enable it from the app, regardless of account type. This is a startup default,
not a permanent restriction; flip it on once you've deployed a strategy you trust to run
without you watching every tick.

`InpBasketTargetEnabledDefault` / `InpBasketEquityTrailEnabledDefault` /
`InpTimeExitEnabledDefault` -- left `false` at startup. Nothing wrong with arming these on
a standard account; they're just per-position/per-session decisions (a target dollar
amount, a trailing distance, a max age) that don't have a one-size-fits-all default worth
baking into a preset, so they're left for you to arm from the app when you actually have
a number in mind.

`InpRescueMaxLossMoney` / `InpRescueMaxMarginFraction` / `InpProfitCycleMaxScalpLoss` --
left at `BridgeEA.mq5`'s shipped defaults (`50.0`, `0.5`, `50.0`). Tighten them the same
way `FTMO_Challenge.set` does if this account is smaller than those money figures assume;
loosen them if it's larger.

## What this preset deliberately does not touch

Same as the FTMO preset: strategy-specific tuning (Strategy X Grid, Z-VWAP, the
Multi-Timeframe Structure engine, Market Regime
detection) is left at `BridgeEA.mq5`'s compiled defaults, since none of those strategies
trade on their own -- each is armed by an explicit `DEPLOY_STRATEGY_*` command carrying
its own per-deploy risk fields. Size those at deploy time. Strategy N Night Scalp and
Strategy S Swing are the exception to "none trade on their own": they still need an explicit
deploy, but then keep trading, across restarts, until stopped from the Dashboard.

## Loading it

1. Attach `BridgeEA` to a chart (see `mt5_ea/README.md`'s Setup section).
2. Right-click the chart -> Expert Advisors -> Properties (or double-click the EA in
   Navigator before attaching).
3. Inputs tab -> Load... -> select `mt5_ea/configs/Standard_Account.set`.
4. Confirm `InpMaxLotCap` and `InpMaxAccountDrawdownPercent` match your own account size
   and risk tolerance before enabling Algo Trading.
