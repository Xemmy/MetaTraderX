# Strategies, trade-management tools and risk limits

## Contents
- Honest framing (read first)
- Deployable strategies
- Position-management tools
- Manual-trade guards
- Account-level protections
- Where each limit is enforced

Sources: `docs/STRATEGY_PLAYBOOK.md` (evidence base + sizing), `mt5_ea/README.md` "Trading model" and the per-feature sections, and `vps_bridge/README.md` "Message payloads". Schema bounds come from `vps_bridge/src/schemas/*.schema.ts`.

## Honest framing (read first)

`docs/STRATEGY_PLAYBOOK.md` states plainly that no configuration produces safe or passive income. ESMA retail CFD loss rates run 74–89%. The repo implements **mean-reversion** strategies (Grid, VWAP, Profit Cycle, Night Scalp) and one trend strategy (Swing). The regime detector exists **to stand down** grids during trends (ADX ≥ 25). When describing features to a user, keep this framing. Don't present Rescue Hedge or Profit Cycle as "recovering" losses: a hedge freezes a loss, and shaving moves floating loss into realized loss.

## Deployable strategies

| Strategy | Command | File | What it does | Risk bound (schema) |
|---|---|---|---|---|
| **X Grid** | `DEPLOY_STRATEGY_X` | `StrategyXGrid.mqh` | One-direction grid across `[rangeStart, rangeEnd]` with `gridLevels` legs. Each leg risks the same money down to one shared `outerSL`, which must sit beyond the whole range. Optional TP1/TP2/TP3 buckets by thirds (`tpParts` 4: quarters, the last a runner with no TP). A TP1 fill moves winners to breakeven and closes the worst `InpGridTP1ClosePct`%. Optional `lotWeights` (lot split presets), or **Fixed lot** (`lotPerLevel`, app 2.75 / EA 4.49): every leg the same lot, the app picks the most legs that fit the max loss at `outerSL` and survive the broker stop-out (`fixed_lot_grid_calculator.dart`), the EA places all or refuses. | `totalRiskPercent` ≤ 20, or exactly 50/100 with `riskTier` HALF/FULL (fixed lot only, no recycling, no broadcast; FULL pauses the kill-switch while live); `gridLevels` 2–500, bridge cap `MAX_GRID_RISK_PERCENT` (15) for untiered grids, regime gate |
| **Z VWAP Fade** | `DEPLOY_STRATEGY_Z_VWAP` | `StrategyZ_VWAP.mqh` | Standing per-symbol watcher. On each closed candle, a close beyond VWAP ± ATR×mult that reverses sells/buys back toward the daily VWAP. Time exit after N candles. SL = max(hard pips, ATR × mult). **Not persisted** across restarts. | ≤ 20, consecutive-loss guard (3) |
| **N Night Scalp** | `DEPLOY_STRATEGY_N_NIGHT_SCALP` | `StrategyN_NightScalp.mqh` | Late-US/Asian session (GMT 21–02 by default) Bollinger + RSI mean reversion with ADX < max and a spread filter (fails closed). One position per deploy, force-closed at session end. Persisted. | ≤ 5 per trade |
| **S Swing** | `DEPLOY_STRATEGY_S_SWING` | `StrategyS_Swing.mqh` | D1 EMA trend + ADX filter, H4 pullback-to-EMA entry, SL from ATR/pullback extreme, TP = R:R × SL, max hold days. Persisted. | ≤ 5 |
| **Max Lot Ladder** | `DEPLOY_MAX_LOT_LADDER` | `MaxLotLadder.mqh` | The app sizes min-lot limit orders from market to the stop so the whole ladder loses exactly 50% (Half) or 100% (Full) of balance at the stop. The EA re-checks and refuses the whole ladder rather than trim it. When a position closes, the remaining limits are cancelled. A Full ladder pauses the kill-switch. | `riskPercent` ∈ {50, 100} |
| **Zones** | `DEPLOY_TRADE_ZONE` (+ `PAUSE`/`RESUME`/`REMOVE_TRADE_ZONE`) | `TradeZones.mqh` | A Buy/Sell price band: an equal-risk ladder of broker LIMIT orders placed at once, all sharing a required SL and TP. Optional `reentries` re-place the ladder after take-profit exits only (a stop loss ends the zone). Persisted; never re-placed after a restart. Hedging accounts only. | `totalRiskPercent` <= 20 (bridge `MAX_GRID_RISK_PERCENT`), whole-ladder refusal, no Trade Copier broadcast |
| Tranche order | `EXECUTE_ORDER` | `BridgeEA.mq5` | A/B/C split (40/30/30): A TP1, B R-multiple, C Chandelier runner, FIBL after A. | lot cap; `stopLoss` required |

- `STOP_STRATEGY_DEPLOY {deployId, closePositions?}` ends a standing N/S deploy.
- Standing strategies and dormant-grid activation run only while **Auto-Strategy** is on (`ENABLE_AUTO_STRATEGY`/`DISABLE_AUTO_STRATEGY`, default off). Manual commands are never gated by it.

**Grid extras** (all in `StrategyXGrid.mqh`):
- Distance-Aware Deployment Guard: parks a grid as *Dormant* until price nears it. `ACTIVATE_DORMANT_GRID` is "Trade Anyway".
- Runner Isolation (`SET_RUNNER_ISOLATION`): keeps the best 33% as runners and banks the worst legs past breakeven.
- Zone Exhaustion Guard (`RESET_ZONE`): stops a level re-arming after `InpMaxZoneRearms` wins.
- Scalp Grid profit cycle with give-back lock (`SET_GRID_RUN_MODE`, "Let it run").
- `MODIFY_GRID`: move `outerSL`/TPs or resize resting legs. It is risk-checked bridge-side.
- Staggered/TWAP execution and Grid Breakeven Lock.

## Position-management tools (mostly `BasketManager.mqh`)

- **Whole basket:** `CLOSE_ALL`, `CANCEL_PENDINGS`, `NUKE_ALL` (both at once), `REVERSE_ALL`, `PANIC_BREAKEVEN`, `SCALE_OUT {percent}`, `SET_BASKET_TARGET`, `SET_BASKET_EQUITY_TRAIL`, `SET_TIME_EXIT_RULE`, `SET_GLOBAL_BREAKEVEN` / `SET_GLOBAL_BREAKEVEN_TRAIL`.
- **Per symbol:** `SET_SYMBOL_BREAKEVEN_CLOSE`, `SET_SYMBOL_BREAKEVEN_LOCK`.
- **Per ticket:** `CLOSE_POSITION`, `CLOSE_POSITIONS {tickets[≤50]}`, `REDUCE_POSITION {ticket, percent}`, `MODIFY_SL_TP` (ticket / orderId / applyToAll + optional `direction`), `SET_TP_LADDER`, `CANCEL_PENDING_ORDER`, `MODIFY_PENDING_ORDER`.
- **Rescue Hedge** (`RESCUE_HEDGE` mode ARM/RELEASE/FLATTEN_HEDGE/FLATTEN_BOTH, `RescueHedge.mqh`): freezes a losing ticket with an opposite hedge capped at the host volume and harvests the hedge toward a net target. Optional deleverage. Hedging accounts only. The schema deliberately has no `side`/`volume`/absolute stop.
- **Profit Cycle** (`START_PROFIT_CYCLE`/`STOP_PROFIT_CYCLE`, `ProfitCycle.mqh`): direction-neutral scalps beside a loser, where each banked scalp partially closes it (`V_shave = V_losing × cashForShave / floatingLoss`). `targetTicket` is a **string**. It can't run on the same ticket as Rescue.
- **Basket Command Scope** (`SET_EA_CONFIG.basketScope`) decides whether bulk commands may also act on hand-opened (magic 0, `includeManual`) and other EAs' (`includeForeign`) positions. Both are false by default, so commands touch only this EA's own positions.

## Manual-trade guards (magic-0 positions, off by default, set via SET_EA_CONFIG)

- **Manual Risk Guard** (`ManualRiskGuard.mqh`): one shared SL per symbol+side so the group risks ≤ X% of balance.
- **Manual TP Guard** (`ManualTpGuard.mqh`): one shared TP in pips or money.
- **Close on Reversal** (`ReversalGuard.mqh`): closes a profitable group on giveback from its peak or a reversal candle. Never below `lockMoney`.
- **Virtual SL/TP** (`VirtualSlTp.mqh`): holds stops inside the EA. Tradeoff: no stop at all while MT5 or the VPS is down.

## Account-level protections

| Control | Where | Behaviour |
|---|---|---|
| No order without SL | bridge schema + EA | Both reject |
| `InpMaxLotCap` | EA `ApplyLotCap` | Hard cap on every sizing path (0 = unlimited) |
| Equity kill-switch | EA `CheckEquityKillSwitch` | Latches `g_emergencyHalt` at `InpMaxAccountDrawdownPercent` (80) below the best closed balance (EA 4.48+, open profit never counts) or the day start. Hedges or closes. Reset only by `RESET_SAFETY_LOCKOUT` or the chart panel. |
| Floating drawdown | bridge `checkDrawdown` | `MAX_DRAWDOWN_PERCENT` |
| Daily realized loss | bridge | `MAX_DAILY_LOSS_MONEY` (500 currency units; **set it to match your balance**) |
| Grid/strategy risk % | bridge `checkGridRisk` | `MAX_GRID_RISK_PERCENT` (15) |
| Free margin ratio | bridge | `MIN_FREE_MARGIN_RATIO_PERCENT` (300) |
| Regime gate | bridge `checkMarketRegimeForGrid` | ADX ≥ `ADX_TREND_THRESHOLD` parks grids (overridable) |
| Slippage | bridge | `MAX_SLIPPAGE_PIPS` (10) vs cached tick |
| Disconnect watchdog | EA | Cancels pending orders after 15 s of bridge silence |

Sizing rule of thumb (playbook): `totalRiskPercent` is the share of balance lost if the stop is hit. Size for a losing *streak*, not for one trade.

## Where each limit is enforced

When changing a limit, change it in **both** tiers where it exists. For example, the EA rejects X/Z `totalRiskPercent > 20`, matching the bridge schema. Keep the app's form bounds in step too (see the `android_app/lib/core/utils/*_calculator.dart` files and the form widgets). Never widen a capital-protection guard to "fix" a rejection without the user's explicit decision.
