# mt5_ea (strict MQL5)

## Contents
- Files
- Lifecycle and event handlers
- Bridge connection
- Order execution model (tranches, FIBL, Chandelier)
- Magic-number bands (ownership)
- Safety mechanisms
- Runtime config (SET_EA_CONFIG / EA_CONFIG)
- State persistence
- Key inputs
- Desk-check, compiling, testing
- MQL5 coding rules for this repo

Long-form doc: `mt5_ea/README.md`, about 2100 lines. Grep it for a command name or input. Its sections are Setup, Desk-check, Strategy Tester, Protocol (outbound + inbound, every command), MTF Structure, Max Lot Ladder, Manual Risk Guard, Manual TP Guard, Close on Reversal, Virtual SL/TP, Disconnect Watchdog, Grid State Persistence, EA Control Panel and Trading model.

## Files

`BridgeEA.mq5` is the only compilable program. It `#include`s every header, so compile **it** in MetaEditor, never a `.mqh` on its own.

| File | Responsibility |
|---|---|
| `BridgeEA.mq5` | Inputs, OnInit/OnTick/OnTimer/OnTradeTransaction/OnChartEvent, socket transport, JSON extract helpers, `HandleIncomingMessage` dispatcher, EXECUTE_ORDER tranches, FIBL, Chandelier, equity kill-switch, telemetry (ACCOUNT_INFO, TICK, BASKET_STATUS, …), broker chart-symbol guard |
| `Logging.mqh` | `InpLogLevel` + `LogError/LogWarn/LogInfo/LogDebug`. A bare `Print` fails the desk-check. |
| `MagicBands.mqh` | Canonical magic-band table + retired-band constants |
| `Common.mqh` | Shared helpers: `ClampD`, `ClampI`, `DayStart`, `TruncateComment`, `ReadWholeFile`, `WriteStateFile`, `PruneClosedTicketVars`, `MoneyPerPriceUnitLoss` |
| `VirtualSlTp.mqh` | Keeps SL/TP inside the EA instead of on the broker server (optional) |
| `StrategyXGrid.mqh` | Strategy X price-range grid: TP1/2/3 buckets, Runner Isolation, Zone Exhaustion, Scalp Grid cycles, dormant grids, MODIFY_GRID, persistence |
| `TradeZones.mqh` | Zones: DEPLOY/PAUSE/RESUME/REMOVE_TRADE_ZONE, limit-order ladders with reentries, `TRADE_ZONES_STATUS` |
| `StrategyZ_VWAP.mqh` | Strategy Z daily-VWAP fade standing watcher |
| `StrategyN_NightScalp.mqh` | Strategy N late-US/Asian mean-reversion scalp (persisted) |
| `StrategyS_Swing.mqh` | Strategy S D1-trend/H4-pullback swing (persisted) |
| `BasketManager.mqh` | Basket tools: CLOSE_ALL, NUKE_ALL, CANCEL_PENDINGS, SCALE_OUT, CLOSE_POSITIONS, REDUCE_POSITION, REVERSE_ALL, PANIC_BREAKEVEN, basket target/equity trail, time exit, symbol breakeven close/lock, MODIFY_SL_TP, SET_TP_LADDER, Basket Command Scope |
| `RescueHedge.mqh` | RESCUE_HEDGE (freeze a loser with an opposite hedge and harvest it), and also hosts `SendEaConfig`/`HandleSetEaConfig` |
| `ProfitCycle.mqh` | START/STOP_PROFIT_CYCLE: scalps beside a loser, banked profit shaves the loser |
| `MaxLotLadder.mqh` | DEPLOY_MAX_LOT_LADDER |
| `ManualRiskGuard.mqh` / `ManualTpGuard.mqh` | Auto SL / TP on hand-opened (magic 0) positions per symbol+side |
| `ReversalGuard.mqh` | Close a profitable symbol+side group when it gives back or a candle reverses |
| `MarketRegimeAnalyzer.mqh` | ADX/SMA regime → `MARKET_REGIME` (gates grid deploys bridge-side) |
| `MtfStructureAnalyzer.mqh` | Read-only multi-timeframe structure, POIs, indicator confluence and (EA 4.50+) the nearest unfilled fair value gaps per timeframe (`InpMtfFvg*`) → `MTF_STRUCTURE` |
| `ControlPanel.mqh` | On-chart buttons: Reset Safety Lockout, Restart/Stop Bridge (via a `Common\Files` control file) |
| `configs/*.set` + `*.md` | `Standard_Account` and `FTMO_Challenge` input presets, each with an explanation |
| `scripts/` | `install-ea.ps1`, `compile-ea.ps1`, `deploy-ea.ps1`, `run-headless.ps1`, `deskcheck.py` (+ tests), `.bat` wrappers |

## Lifecycle and event handlers (`BridgeEA.mq5`)

- `OnInit`: normalizes inputs, restores persisted state (grid, groups, standing strategies, EA_CONFIG overrides, kill-switch baseline, virtual SL/TP), starts a millisecond timer at `InpSocketPollMs` (100 ms), and warns on a non-hedging account. In the Strategy Tester it skips the bridge entirely.
- `OnTimer` is the main loop. It polls the socket, runs the watchdog, sweeps the guards (manual risk/TP, reversal, virtual SL/TP), runs the Chandelier/breakeven sweeps every `InpChandelierCheckSec` (5 s), sends `BASKET_STATUS` every `InpBasketStatusIntervalSec` (1 s, only while positions are open) and checks the kill-switch. It also runs the deferred chart-symbol check.
- `OnTick`: work driven by the chart symbol. Autonomous entries (dormant-grid activation, Z/N/S signals, TWAP slices) run only while `g_AutoStrategyActive` is on.
- `OnTradeTransaction`: maps a deal's magic back to its group, grid, strategy or rescue and emits `TRADE_UPDATE`. It triggers FIBL, grid TP1 actions and Zone Exhaustion re-arms.
- `OnChartEvent`: Control Panel buttons.
- `OnDeinit`: persists state.

## Bridge connection

- The EA is a TCP **client** to `InpBridgeHost:InpBridgePort` (127.0.0.1:5555). Native `Socket*` calls require `127.0.0.1` in *Tools > Options > Expert Advisors > Allow WebRequest*.
- On connect it sends INIT (`account_id`), then `ACCOUNT_INFO` (once), `MARKET_WATCH_SYMBOLS`, `EA_CONFIG` and `STRATEGY_DEPLOYS_STATUS`, and forces the next `MTF_STRUCTURE` broadcast. `ConnectBridge`/`TryReconnect` retry with backoff.
- `HandleIncomingMessage(line)` dispatches by `type`. Unknown types are dropped (open item: log them and return an error).
- **Disconnect watchdog** (`CheckBridgeWatchdog`): if nothing arrives for `InpWatchdogDisconnectSec` (15 s) while the socket is connected, or for `InpWatchdogReconnectGraceSec` (120 s) while reconnecting, it cancels the EA's **pending orders** only.

## Order execution model

- **EXECUTE_ORDER** (`HandleExecuteOrder → OpenTrancheGroup`): `stopLoss` is required and sets the size. The risk-derived total lot is split across tranches A/B/C by `InpTrancheA/B/C_Pct` (40/30/30) and sent with `OrderSendAsync`.
  - A (Scalp): TP = the order's `takeProfit`, or 1R.
  - B (Structure): TP = `InpTrancheB_RMultiple` × SL distance.
  - C (Runner): no TP. A Chandelier ATR trail (`InpChandelierLookback`/`Timeframe`) only ever tightens it.
- **FIBL** (fee-inclusive breakeven lock): when A hits TP, B and C move their stops to entry + spread + commission + swap + `InpFIBL_BufferPips`.
- `volume` from the app is always a literal lot size. `ApplyLotCap` enforces `InpMaxLotCap` (default 30, 0 = unlimited) on every sizing path.
- `PipSize()` gives 10 points on 3/5-digit quotes and 1 point otherwise. `PipsToPoints()` converts for `deviation`.
- `reanchorStops` (EA 3.30+) shifts SL/TP by the entry-vs-`price` difference for cross-broker copies.
- Account must be **hedging** (`IsHedgingAccount()` checks `== ACCOUNT_MARGIN_MODE_RETAIL_HEDGING`). Tranches, Rescue and Profit Cycle need it.

## Magic-number bands (ownership)

Everything is relative to `InpMagicBase` (default 900000). The canonical table is in `MagicBands.mqh`:

| Offset range | Owner |
|---|---|
| `[0, 500000)` | EXECUTE_ORDER tranche groups (`base + groupId*10 + tranche`) |
| `[500000, 600000)` | Grid legs (`base + 500000 + gridId*1000 + level`, so ~100 deploys per EA session) |
| `[600000, 900000)` | reserved (retired Martingale/DCA) |
| `[900000, 1100000)` | Z VWAP |
| `[1100000, 1200000)` | Night Scalp |
| `[1200000, 1300000)` | Swing |
| `[1300000, 1500000)` | reserved (retired Envelopes/Trend) |
| `[1500000, 1600000)` | Profit Cycle scalps (slot < 50) |
| `[1600000, 1700000)` | Zones (`TradeZones.mqh`): `base + 1600000 + slot*10 + leg` |
| `[1700000, 1800000)` | Rescue Hedge legs |
| `[1800000, 1900000)` | Max Lot Ladders |
| `1900000` exactly | Kill-switch hedge; this is also `IsOurMagic`'s upper bound |

A new band goes **into a gap or between bands, never above** the kill-switch magic. Anything above it is treated as another EA's. Magic 0 means hand-opened, which only the manual guards (and Basket Command Scope, if configured) touch.

## Safety mechanisms

- **Equity kill-switch** (`CheckEquityKillSwitch`): trips when equity falls `InpMaxAccountDrawdownPercent` (80, 0 = off, else 1–99) below the baseline. `InpKillSwitchBaseline` sets the baseline: `KS_BASE_PEAK` (the session's best **closed** balance, the default; since EA 4.48 open profit never raises it, seeded at min(balance, equity)) or `KS_BASE_DAY_START` (daily, persisted; used by the FTMO preset). On a trip it latches `g_emergencyHalt`, hedges (`InpKillSwitchPreferHedge`) or closes owned positions, and broadcasts `EMERGENCY_HALT`. Every entry path refuses while it is latched. It is unlatched by `RESET_SAFETY_LOCKOUT` or the Control Panel, which reseeds from live equity and sends `SAFETY_LOCKOUT_CLEARED`. A FULL Max Lot Ladder pauses it.
- **No SL, no order**: the EA rejects SL-less orders independently of the bridge.
- **Breakeven sweeps only tighten**, so they never undo a Chandelier trail.
- **Governing invariant** (Rescue/Profit Cycle/tuning): a live config change may only refuse future actions, never open or close positions.
- Rescue Hedge and Profit Cycle are mutually exclusive on one ticket.

## Runtime config (SET_EA_CONFIG / EA_CONFIG)

MQL5 `input`s are read-only, so the EA seeds mutable globals from them. `SET_EA_CONFIG` overrides groups such as `rescue`, `killSwitch`, `gridBreakeven`, `globalBreakeven`, `globalBreakevenTrail`, `basketScope`, `manualRiskGuard`, `manualTpGuard`, `reversalGuard` and `virtualSlTp`. Overrides are persisted to `MTX_EaConfig…json`, restored on start and diffed against the Inputs dialog (with a warning on mismatch). `EA_CONFIG` reports `effective`/`seed`/`settable`/`bounds`/`notes`. Some fields are deliberately not settable from the wire: `magicOffset`, `adoptForeignMagic`, `minSlSpreadMult`, `maxMarginFraction`.

## State persistence (`MQL5/Files`, per login + magic base)

- `MTX_GridState_<login>_<magic>.json`: grid ladders/cycles, written on OnDeinit and periodically.
- `MTX_GroupState_<login>_<magic>.json`: tranche groups and `g_groupSeq`.
- `MTX_StandingStrategies_<login>_<magic>.json`: Night Scalp / Swing deploys.
- `MTX_EaConfig…`: runtime overrides.
- Terminal GlobalVariables (`MTX_MRG_`, `MTX_MTG_`, `MTX_VSL_`, `MTX_VTP_`, `MTX_MLL_RISK_`, …): per-ticket guard and virtual-level state.
- **Not persisted:** Z VWAP deploys, Rescue slots, Profit Cycles and the grid `trailingStop` opt-in (open items).

On restore, each saved entry is reconciled against live positions and orders by magic. A live leg with no record keeps its broker SL/TP but becomes "unmanaged".

## Key inputs (defaults)

`InpBridgeHost` 127.0.0.1, `InpBridgePort` 5555, `InpSocketPollMs` 100, `InpMagicBase` 900000, `InpMaxLotCap` 30, `InpMaxAccountDrawdownPercent` 80, `InpKillSwitchPreferHedge` true, `InpAutoStrategyActiveDefault` false, `InpTrancheA/B/C_Pct` 40/30/30, `InpChandelierCheckSec` 5, `InpMaxGridLevels` 500 (must stay ≤ 999), `InpLogLevel` errors-only, `InpWatchdogDisconnectSec` 15. Presets in `configs/*.set` cover the risk-relevant subset.

## Desk-check, compiling, testing

- There is **no MQL5 compiler in CI or in cloud sessions**. `.github/workflows/mt5-ea-ci.yml` runs `scripts/deskcheck.py`, which checks brace/paren balance, StringFormat arity, that `MqlTradeRequest/Result` are `ZeroMemory`'d, that `OrderSend*`, `Copy*` and indicator-handle results are checked, and that there is no bare `Print`.
- Run `python3 mt5_ea/scripts/test_deskcheck.py && python3 mt5_ea/scripts/deskcheck.py mt5_ea/*.mqh mt5_ea/*.mq5`.
- A real compile needs `scripts/compile-ea.ps1` or MetaEditor F7 on Windows.
- **Strategy Tester:** `InpTesterAutoTrade` synthesizes EXECUTE_ORDERs. `InpNsTesterDeploy`/`InpSwTesterDeploy` deploy N/S. Set `InpNsTesterGmtOffsetHours` and the MTF manual GMT offset there.
- Always tell the user that EA changes still need a MetaEditor compile and a demo run.

## MQL5 coding rules for this repo

- Use `OrderSendAsync`/`OrderSend` with a `ZeroMemory`'d `MqlTradeRequest`/`MqlTradeResult`. Check the return value and log `GetLastError()`/the retcode. No `CTrade`, no DLLs, no STL.
- 64-bit values (tickets, epoch ms) use `%I64d` in `StringFormat`.
- Indicator handles: check against `INVALID_HANDLE`, cache per symbol/timeframe and release them.
- Read prices from the side the close fills on: bid for BUY, ask for SELL.
- Normalize volumes with `NormalizeVolume` (floor to step) and prices to tick size. Respect `SYMBOL_TRADE_STOPS_LEVEL`/freeze level.
- Log through `Log*` helpers only.
