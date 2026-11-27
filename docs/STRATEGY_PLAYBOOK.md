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

Two families of strategy have survived long out-of-sample scrutiny. This repo implements the second
(mean reversion); the first is described because it is the natural complement to it.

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

**In this repo: not implemented.** A Donchian-breakout `StrategyTrend.mqh` existed in EA 2.x but the
app never had a way to deploy it, so it was removed in EA 3.00 (vps_bridge 1.0.0). The regime
detector (`MarketRegimeAnalyzer.mqh`) that would gate it is still here — it is what pauses the grid.

### 2. Mean reversion / range harvesting — the short-volatility engine

Wins often and small, loses rarely and large — the mirror image. Real in ranging conditions, and
the family this repo already implemented in depth.

**In this repo: Grid (Strategy X), VWAP Fade (Strategy Z), Profit Cycle.**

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

This repo detects trending regimes **only in order to stand down** — `ADX ≥ 25` pauses the grid
(`checkMarketRegimeForGrid`) and nothing replaces it. That is a deliberate scope limit, not an
oversight: during a strong trend the correct action for a mean-reversion book is to be flat.

---

## Zones (a discretionary tool, not an edge)

A Zone is a Buy or Sell price band the trader marks by hand; the EA rests an equal-risk ladder of limit
orders inside it, all sharing one stop loss and one take profit. It automates *placement*, not the
decision that the level matters. Nothing in this repo shows that a level the trader drew has any edge, so
treat each zone as a trade idea with a defined loss, not as a source of income.

- **Risk is per ladder**: `totalRiskPercent` is the share of balance lost if every limit fills and the
  stop is hit. Size it for a losing *streak*, not one trade.
- **Reentries** re-place the same ladder after a take-profit exit only; a stop loss ends the zone. Only one
  ladder is live at a time, so reentries add *attempts*, never exposure. They do not make a level more
  likely to hold, and a run of take profits followed by one stop loss can give back more than it made.
- **Limits fill into weakness.** A Buy zone buys as price falls, so a zone that fails fills every leg
  on the way to the stop: the full ladder is the loss you sized for.

## The risk controls already in place

These apply to every strategy. They are the part that determines whether a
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
| Regime gate | `checkMarketRegimeForGrid` | Parks new grids while the market trends |

Set `MAX_DAILY_LOSS_MONEY` deliberately — it defaults to `500` units of account currency, which is
meaningless until compared to your actual balance.

### Sizing, concretely

`totalRiskPercent` is percent of balance risked **if the stop is hit**. At `1.0` on a $10,000
account, one full stop-out costs about $100. Six consecutive losses is roughly $600, or 6%.

Run the arithmetic for the streak, not the trade. If ten losses in a row would end your
participation, your per-trade risk is too high, regardless of what any backtest says.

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
