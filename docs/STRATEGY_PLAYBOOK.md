# Strategy Playbook

How to use what's in this repo, what the evidence behind each piece actually is, and what it can
and cannot be expected to do.

---

## Read this part first

**No configuration of this system produces safe, consistent profit, and none of it is passive
income.** That is not modesty about the code — it is the single most important fact for deciding
how to use it.

Three things are true at once:

1. **Trading returns are not an income stream.** An income stream has a positive expected value
   you can draw on a schedule. Trading returns arrive in clumps, in an unpredictable order, with
   losing stretches long enough to be indistinguishable from a broken strategy while you are
   inside one. A strategy with a genuine edge still spends much of its life below its own high
   water mark.
2. **Automation removes the labour, not the risk.** An EA that runs unattended is still taking
   directional risk on every position. "Passive" describes your time, never your capital.
3. **The retail base rate is bad.** Under ESMA disclosure rules, brokers publish the share of
   retail CFD accounts that lose money; the figures cluster in the **74–89%** range. Leveraged FX
   and CFD trading is a negative-sum game after spread, commission and swap, and that arithmetic
   applies to this repo as much as to anything else.

What this repo can honestly offer is narrower and still worth having: **strategies with a
documented basis, implemented carefully, with the risk controls wired in rather than bolted on** —
so that when you lose, you lose an amount you chose in advance.

If you want the closest legitimate thing to "safe and consistent passive income", it is a
diversified low-cost index fund held for decades — not leveraged FX. That is a genuinely different
product, and it is the honest answer to that part of the question. Everything below is about
running this system well, which is a separate goal from that one.

---

## What the evidence actually supports

Two families of strategy have survived long out-of-sample scrutiny. This repo now implements both.

### 1. Trend following / time-series momentum — the long-volatility engine

The best-documented systematic edge in liquid futures and FX. Moskowitz, Ooi & Pedersen (2012)
found an instrument's own past 12-month return positively predicts its next-month return across
58 futures and forwards over 25+ years, reporting a Sharpe of roughly **1.28** for the composite
versus **0.38** for buy-and-hold. Hurst, Ooi & Pedersen extended the test back to **1880 across 67
markets** and found the effect persisted, including strong performance during equity crises — 2008
being the clearest case, where short equity and long bond/FX positions paid while equities fell.

Its signature is **positive skew**: a low hit rate (frequently under 50%) with a small number of
winners running many multiples of their initial risk. That shape is why it survives — and why it is
psychologically hard to hold.

**In this repo: `mt5_ea/StrategyTrend.mqh` (`DEPLOY_STRATEGY_TREND`).**

### 2. Mean reversion / range harvesting — the short-volatility engine

Wins often and small, loses rarely and large — the mirror image. Real in ranging conditions, and
the family this repo already implemented in depth.

**In this repo: Strategy X Grid, Strategy Z VWAP, Strategy Envelopes, Profit Cycle.**

Note the asymmetry honestly: a grid's profit per cycle is bounded by its spacing, while its
worst-case loss is bounded only by your margin. Grid and martingale EAs have a well-earned
reputation for long smooth equity curves that end in a single catastrophic drawdown, because the
structure keeps adding exposure against a move that does not stop. This repo's grid is *not*
martingale (lots do not double), and it is gated by ADX, drawdown, margin-ratio and daily-loss
guards — but the shape of the risk is what it is.

### Why running both matters more than picking one

The two families fail in opposite conditions. Mean reversion's worst case is a sustained trend;
trend following's worst case is a choppy range. Their return streams are roughly uncorrelated and,
during strong trend episodes, anticorrelated.

Before this change the repo detected trending regimes **only in order to stand down** — `ADX ≥ 25`
paused the grid and nothing replaced it. `StrategyTrend.mqh` closes that hole: it is gated ON by
the same condition that gates the grid OFF.

```
                  RANGING                         TRENDING
              ┌──────────────────────────┬──────────────────────────┐
  Grid /      │  ACTIVE                  │  BLOCKED                 │
  Z VWAP /    │  harvests the range      │  checkMarketRegimeForGrid│
  Envelopes   │                          │                          │
              ├──────────────────────────┼──────────────────────────┤
  Strategy    │  BLOCKED                 │  ACTIVE                  │
  Trend       │  checkMarketRegimeForTrend  rides the move          │
              └──────────────────────────┴──────────────────────────┘
```

`vps_bridge/test/trendRiskGuard.test.ts` asserts this property directly: for any given regime
verdict on a symbol, the two guards never both allow.

---

## Deploying Strategy Trend

### What it does

Donchian-channel breakout with an ATR stop, volatility-targeted sizing, and **no take-profit**.

| Element | Rule |
|---|---|
| Entry | Candle **closes** beyond the `entryPeriod` channel by `breakoutBufferAtr × ATR` |
| Regime gate | `ADX ≥ minAdx` on the deploy's own symbol/timeframe |
| Stop | `atrStopMultiple × ATR` from entry (always a real broker SL) |
| Size | `totalRiskPercent / maxUnits` per unit, sized against the ATR stop distance |
| Exit | Opposite `exitPeriod` channel break · Chandelier trail · the ATR stop |
| Pyramiding | Optional adds every `0.5 × ATR`, all stops re-anchored to the newest entry |
| Cooldown | `InpTrendCooldownCandles` after going flat |

### Why there is no take-profit

This is the design decision most likely to be "fixed" by a later reader, so it is stated plainly:
**a fixed take-profit inverts this strategy's edge.**

The expectancy lives entirely in the right tail. Capping the winner truncates exactly that tail
while leaving the full left tail intact — you keep every loss and give up the trades that pay for
them, producing a negative-skew system with a worse edge than the mean-reversion strategies this
was added to complement. The schema is `additionalProperties: false` specifically so a `takeProfit`
field cannot be silently accepted and ignored.

This is also why **`trailingStop: true` matters more here than anywhere else**: with no target, the
Chandelier trail is the mechanism that converts a large *open* profit into a realized one without
capping the run that produced it.

### Sending a deploy

Minimal — everything unset falls back to the EA's `InpTrend*` inputs:

```json
{
  "type": "DEPLOY_STRATEGY_TREND",
  "payload": {
    "deployId": "trend-eurusd-1",
    "symbol": "EURUSD",
    "totalRiskPercent": 0.5,
    "trailingStop": true
  }
}
```

Fully specified:

```json
{
  "type": "DEPLOY_STRATEGY_TREND",
  "payload": {
    "deployId": "trend-eurusd-1",
    "symbol": "EURUSD",
    "totalRiskPercent": 1.0,
    "entryPeriod": 20,
    "exitPeriod": 10,
    "atrStopMultiple": 2.0,
    "breakoutBufferAtr": 0.10,
    "maxUnits": 4,
    "minAdx": 25,
    "trailingStop": true
  }
}
```

From Dart:

```dart
final payload = DeployStrategyTrendPayload(
  deployId: 'trend-eurusd-1',
  symbol: 'EURUSD',
  totalRiskPercent: 0.5,
  trailingStop: true,
);
ws.sendDeployStrategyTrend(payload.toJson(), accountId: accountId);
```

The envelope is HMAC-signed by the existing `_sendSigned` path — nothing strategy-specific about
authentication.

### Parameters, and what moving them costs you

| Field | Default | Effect of raising it |
|---|---|---|
| `entryPeriod` | 20 | Fewer, higher-quality signals; later entries; longer flat stretches |
| `exitPeriod` | 10 | Holds losers and winners longer. Must stay below `entryPeriod` (the EA clamps it to half if not) |
| `atrStopMultiple` | 2.0 | Fewer stop-outs, larger loss each time. Size per unit shrinks to compensate, so risk % is unchanged |
| `breakoutBufferAtr` | 0.10 | Fewer false breakouts, worse entry price on the real ones. `0` = textbook rule |
| `maxUnits` | 1 | More exposure in trends that keep going. **Does not raise total risk** — risk is split across the budget |
| `minAdx` | 20 | Stricter regime filter; fewer trades |

`totalRiskPercent` is **total across all units.** Raising `maxUnits` from 1 to 4 does not quadruple
your risk; it splits the same budget four ways and re-anchors all stops on each add.

### Suggested starting points

Not recommendations to trade — starting points to *test*.

- **Conservative / first live run:** `totalRiskPercent: 0.25–0.5`, `maxUnits: 1`, defaults
  otherwise, `trailingStop: true`, one symbol, H1 or H4.
- **Classic Turtle shape:** `entryPeriod: 20`, `exitPeriod: 10`, `atrStopMultiple: 2`,
  `maxUnits: 4`, `breakoutBufferAtr: 0.10`, D1.
- **Slower, fewer whipsaws:** `entryPeriod: 55`, `exitPeriod: 20`, `minAdx: 25`, H4/D1.

Higher timeframes suit this strategy. On M5/M15 the spread and swap costs of frequent false
breakouts consume the edge.

---

## Backtest it before it sees money

You do not have to take any of the above on faith, and you should not.

1. Attach `BridgeEA` in the MT5 Strategy Tester (no `vps_bridge` needed — the EA detects
   `MQL_TESTER` and skips the bridge).
2. Set **`InpTesterArmTrend = true`**. This arms Strategy Trend on the tester's symbol at `OnInit`
   through the real `HandleDeployStrategyTrend` path. It needs no synthesized order stream and
   does **not** require `InpTesterAutoTrade`.
3. Set `InpTesterTrendRiskPercent`, and leave `InpTesterTrendTrailingStop = true`.
4. Everything else comes from the `InpTrend*` inputs — so the **optimizer can sweep them directly**.

Reading the results honestly:

- **Give it years.** A handful of trades tells you nothing about a strategy whose returns are a few
  large winners in a long tail of small losses.
- **Expect a hit rate under 50%.** That is the design, not a fault. Judge it on the profit factor
  and the size of the average win versus the average loss.
- **Look at max drawdown and its duration first**, before the profit figure. Drawdown duration is
  what actually causes people to abandon a working system.
- **Confirm out-of-sample.** Optimize on one period, verify on a later one you did not fit to. The
  parameter set at the top of an optimization table is the one most likely to be overfit.
- **Use real spread and swap.** Overnight swap on a multi-week hold is a first-order cost here, not
  a rounding error.

---

## The risk controls already in place

These predate this change and apply to every strategy. They are the part that determines whether a
bad stretch is survivable.

| Control | Where | What it does |
|---|---|---|
| No order without a stop | EA + bridge, independently | Both layers reject an SL-less order |
| Hard lot cap | `InpMaxLotCap` | Caps size regardless of the risk-derived figure |
| Account risk ceiling | `checkGridRisk` | Rejects any deploy above `MAX_GRID_RISK_PERCENT` |
| Floating drawdown | `checkDrawdown` | Blocks new entries past `MAX_DRAWDOWN_PERCENT` |
| Daily realized loss | `checkDailyLossLimit` | Blocks new entries past `MAX_DAILY_LOSS_MONEY` over 24h |
| Free margin ratio | `checkGridMarginRequirement` | Rejects deploys leaving margin below `MIN_FREE_MARGIN_RATIO_PERCENT` |
| Equity kill-switch | `g_emergencyHalt` | Latches; every entry path refuses while set |
| Regime gates | `checkMarketRegimeForGrid` / `checkMarketRegimeForTrend` | Keeps the two families out of each other's regime |

Set `MAX_DAILY_LOSS_MONEY` deliberately — it defaults to `500` units of account currency, which is
meaningless until compared to your actual balance.

### Sizing, concretely

`totalRiskPercent` is percent of balance risked **if the stop is hit**. At `1.0` on a $10,000
account, one full stop-out costs about $100. Six consecutive losses — entirely ordinary for a trend
follower — is roughly $600, or 6%.

Run the arithmetic for the streak, not the trade. If ten losses in a row would end your
participation, your per-trade risk is too high, regardless of what any backtest says.

---

## Running the two engines together

The point of adding Strategy Trend is the combination, not the strategy alone.

- **Do not run both on the same symbol at the same time.** The regime guards make this awkward on
  purpose. Same-symbol, same-time means the trend deploy's stop-out and the grid's adverse
  excursion are the *same* price move hitting you twice.
- **Split the risk budget.** If your total is 2%, that is (say) 1% mean-reversion and 1% trend —
  not 2% each. Diversification is a property of the whole book.
- **Expect them to take turns.** In a range the grid earns and the trend deploy bleeds small
  losses; in a trend the reverse. Judging either in isolation over a short window will lead you to
  switch off whichever is currently out of phase, which is the reliable way to capture the worst of
  both.
- **Let the trend deploy sit flat.** Long idle stretches are correct behaviour — it should be out
  of the market whenever ADX is below the floor. Idle is not broken.

---

## Sources

- [Moskowitz, Ooi & Pedersen, *Time Series Momentum* (2012)](https://www.aqr.com/Insights/Research/Journal-Article/Time-Series-Momentum) ([SSRN](https://papers.ssrn.com/sol3/papers.cfm?abstract_id=2089463), [full text](https://elmwealth.com/wp-content/uploads/2017/06/timeseriesmomentum.pdf))
- [Time series momentum: the academic evidence behind trend-following strategies](https://www.pfolio.io/academy/time-series-momentum) — summary of the 1880–present extension
- [Volatility Targeting Improves Risk-Adjusted Returns — Alpha Architect](https://alphaarchitect.com/volatility-targeting-improves-risk-adjusted-returns/)
- [The Impact of Volatility Targeting — Man Group](https://www.man.com/insights/the-impact-of-volatility-targeting)
- [Position Sizing in Trend-Following — Concretum Group](https://concretumgroup.com/position-sizing-in-trend-following-comparing-volatility-targeting-volatility-parity-and-pyramiding/)
- [Turtle Trading rules and Donchian parameters — Alchemy Markets](https://alchemymarkets.com/education/strategies/turtle-trading-guide/)
- [Donchian Breakouts in the algo era](https://fxnx.com/en/blog/turtle-trading-algo-era-mastering-donchian-breakouts-modern) — on decayed edge at naked channel levels
- [The Risks of Grid EAs — EATested](https://eatested.com/installing-expert-advisors/risks-of-using-grid-expert-advisors/)
- [Grid Trading: the trend-vs-range maths](https://www.alphaexcapital.com/forex/forex-trading-strategies/grid-scalping) — bounded profit vs. unbounded loss, and the ESMA 74–89% figure
