# mt5_ea

Native MQL5 Expert Advisor that hosts the MT5-side of the trade pipeline: connects out to
`vps_bridge` over loopback TCP, executes orders, and manages positions.

```
vps_bridge  <--TCP (127.0.0.1:5555, loopback, newline-JSON)-->  BridgeEA.mq5  <-->  MT5 terminal
```

## Setup

### Windows install script

```powershell
.\scripts\install-ea.ps1
```

Auto-detects your MetaTrader 5 terminal's data folder (asks you to pick if more than one is
installed) and copies `BridgeEA.mq5` plus every `.mqh` header it `#include`s -- `StrategyXGrid.mqh`,
`StrategyZ_VWAP.mqh`, `StrategyN_NightScalp.mqh`, `StrategyS_Swing.mqh`, `Logging.mqh`,
`MagicBands.mqh`, `Common.mqh`, `BasketManager.mqh`, `RescueHedge.mqh`, `ProfitCycle.mqh`,
`MarketRegimeAnalyzer.mqh`, `MtfStructureAnalyzer.mqh` and `ControlPanel.mqh` (the compile fails without every one of them sitting alongside `BridgeEA.mq5`) --
into its `MQL5/Experts/` folder. Pass
`-MetaEditorPath` to also have
it compile the EA for you via
MetaEditor's command line; otherwise open MetaEditor and press F7 yourself -- **on `BridgeEA.mq5`,
not the `.mqh` headers**: they have no standalone program of their own, so compiling one directly
fails with a wall of "undeclared identifier" errors for every helper (`SendTradeUpdate`,
`InpMagicBase`, ...) that actually lives in `BridgeEA.mq5`. It prints the remaining GUI-only steps
(Algo Trading, allow-list, attach to chart, hedging mode) at the end -- see
`scripts/install-ea.ps1 -?` for all parameters.

### Redeploying to every terminal at once

**Step 2** of the redeploy workflow (run `vps_bridge`'s `1_Restart-Bridge.bat` first -- see
[vps_bridge/README.md](../vps_bridge/README.md#updating)). Double-click **`scripts\2_Deploy-EA.bat`**
-- no commands or flags needed. Or from PowerShell:

```powershell
.\scripts\deploy-ea.ps1
```

Once `BridgeEA.ex5` is compiled, this copies the compiled `.ex5` plus every source file into
**every** detected terminal's `MQL5/Experts/` folder. It never stops, closes, or restarts MT5 --
if a terminal has BridgeEA attached to a live chart, Windows may refuse to overwrite its `.ex5`
there (a sharing-violation warning); that one terminal is skipped rather than killed, and picks up
the new build once you remove/re-attach the EA or restart that terminal yourself. See
`scripts/deploy-ea.ps1 -?` for all parameters, and the root-level
[`scripts/deploy-all.ps1`](../scripts/deploy-all.ps1) / **`scripts\Deploy-All.bat`** to do everything
in one click: pull the latest repo, compile `BridgeEA.ex5` (via `scripts/compile-ea.ps1`, which finds
`metaeditor64.exe` on its own and aborts on any compile error), update + restart `vps_bridge`, then
run this with the freshly compiled `.ex5`.

### Running headless with a config preset preloaded

**Step 3 (optional)** -- only needed if a terminal isn't already running after steps 1-2. Double-click
**`scripts\3_Run-Headless.bat`** -- no commands or flags needed (uses the Standard_Account preset,
EURUSD, M15). Or from PowerShell:

```powershell
.\scripts\run-headless.ps1 -Preset FTMO_Challenge -Symbol XAUUSD -Period M15
```

MT5 has no true background mode, but `/config:` startup opens it already logged in with
`BridgeEA` already attached to a chart and one of `configs/*.set`'s presets already loaded as its
inputs -- nothing to click once the window appears. `-All` launches every detected terminal at
once. See `scripts/run-headless.ps1 -?` for credentials handling and every parameter. Algo Trading
and the `127.0.0.1` WebRequest allow-list (below) are still one-time GUI-only settings this cannot
preload. (Accounts added from the app via `vps_bridge` get Algo Trading pre-set, and the allow-list copied from the template terminal's `config\common.ini`, so set it once in the template.)

### Manual steps (or what the script above automates)

1. Copy `BridgeEA.mq5` and every `.mqh` file in this directory (`StrategyXGrid.mqh`,
   `StrategyZ_VWAP.mqh`, `StrategyN_NightScalp.mqh`, `StrategyS_Swing.mqh`, `Logging.mqh`,
   `MagicBands.mqh`, `Common.mqh`, `BasketManager.mqh`, `RescueHedge.mqh`, `ProfitCycle.mqh`, `MarketRegimeAnalyzer.mqh`, `MtfStructureAnalyzer.mqh`,
   `ControlPanel.mqh`) into `MQL5/Experts/` in your terminal's data folder, then compile
   **`BridgeEA.mq5`** in MetaEditor (not any `.mqh` file -- see above).
2. In the terminal: **Tools > Options > Expert Advisors**
   - Enable "Allow Algo Trading".
   - Enable "Allow WebRequest for listed URL" and add `127.0.0.1` — the native `Socket*`
     functions are gated by this same allow-list.
3. Start `vps_bridge` first (or the EA's own reconnect loop will pick it up once it's up).
4. Attach `BridgeEA` to any chart. It talks to whatever symbol/account the terminal is logged
   into; `EXECUTE_ORDER` requests can target any symbol, not just the chart's own.
5. Use a **hedging-mode** account. Multi-tranche positions rely on holding three independent
   same-symbol/same-direction positions at once; a netting account merges them into a single
   net position and breaks per-tranche SL/TP tracking. The EA logs a warning on `OnInit` if the
   account is in netting mode.

### Account presets (`.set` files)

`configs/FTMO_Challenge.set` and `configs/Standard_Account.set` are partial MT5 input
presets covering the risk-relevant inputs (lot cap, the equity kill-switch, basket
command scope, and which automations are armed at startup) -- load one from the Inputs
tab's Load... button after attaching the EA. Each has a matching `.md` spec in the same
directory explaining every value and, for the FTMO preset in particular, why
`InpMaxAccountDrawdownPercent` is, by default, measured from the session's **best closed balance**
(EA 4.48+: seeded at min(balance, equity), raised only by realized profit, so giving back open profit
never trips it; before 4.48 it was the equity high-water mark) and **not** the same thing
as a prop firm's daily drawdown rule. Set `InpKillSwitchBaseline=1` (`KS_BASE_DAY_START`) to
measure it from a daily base instead (server-day start max(balance, equity), raised by realized profit, stored across restarts) -- the FTMO preset does.
Read the spec before trading a real challenge on it.

## Desk-check (CI)

There is no MQL5 compiler or test harness in CI, so `mt5_ea/**` changes are gated by a static
lint instead: `.github/workflows/mt5-ea-ci.yml` runs `mt5_ea/scripts/deskcheck.py` on every
`.mq5`/`.mqh` file on `pull_request` and `push` (to `main` and
`claude/trade-manager-ecosystem-ydk7np`), non-optional -- a red run blocks the change.

It is a **lint, not a build**: it cannot tell you the EA compiles, only that it doesn't have the
faults below. It checks:

- Brace/paren balance (comments, strings and char literals stripped first), with the line of the
  unmatched opener reported.
- `StringFormat`/`PrintFormat` argument count vs. specifier count.
- Every local `MqlTradeRequest`/`MqlTradeResult` is `ZeroMemory`'d before use.
- `OrderSendAsync`/`OrderSend`/`OrderCheck`'s return value is consumed (an `if`, an assignment, a
  `return`, or a boolean operator).
- Series/indicator `Copy*` calls' return value is consumed.
- An indicator handle (`iATR`, `iADX`, `iMA`, ...) is checked against `INVALID_HANDLE` nearby.

Run it yourself before pushing:

```bash
python3 mt5_ea/scripts/test_deskcheck.py                       # tests the checker itself
python3 mt5_ea/scripts/deskcheck.py mt5_ea/*.mqh mt5_ea/*.mq5   # checks the EA sources
```

See `deskcheck.py`'s module docstring and `docs/MQL5_DESKCHECK_PLAN.md` for the full design and
the parser bug that kept this tool from ever gating anything until now.

## Strategy Tester (forward/backtesting without a live vps_bridge)

`BridgeEA` detects `MQLInfoInteger(MQL_TESTER)` and skips the live bridge connection entirely
inside Strategy Tester (backtest, optimization, or Visual Mode) -- there is no `vps_bridge`
process reachable from a backtest, so `ConnectBridge`/`TryReconnect`/`PollSocket`/`SendTickUpdate`
are all no-ops there instead of retrying a connection that can never succeed.

1. Attach `BridgeEA` in the Strategy Tester the same way you would to a live chart (select the
   symbol/period/date range as usual).
2. Set input **`InpTesterAutoTrade = true`** to have the EA generate its own `EXECUTE_ORDER`
   commands straight from the tester's simulated ticks -- every `InpTesterOrderEveryNBars` closed
   bars (default 20) it synthesizes one order and feeds it through the exact same
   `HandleExecuteOrder -> OpenTrancheGroup` code path a real bridge-forwarded command takes, so
   multi-tranche splitting (A-Scalp/B-Structure/C-Runner), FIBL, and the Chandelier trail are all
   exercised against real historical price action with zero network dependency.
   - `InpTesterSide` — `TESTER_SIDE_ALTERNATE` (default, alternates BUY/SELL each time),
     `TESTER_SIDE_BUY`, or `TESTER_SIDE_SELL`.
   - `InpTesterRiskPercent` / `InpTesterSLPips` / `InpTesterTPPips` — risk % and SL/TP distance
     (pips) used for each synthesized order.
3. Leave `InpTesterAutoTrade = false` (the default) to backtest/forward-test everything else --
   Chandelier trailing, FIBL, `GlobalBreakevenManager`, the Basket & Execution Control Tools --
   against positions you open manually in Visual Mode, without any synthesized orders competing
   for the same account.

The standing strategies have their own switches: **`InpNsTesterDeploy = true`** deploys Strategy N
Night Scalp, and **`InpSwTesterDeploy = true`** deploys Strategy S Swing, on the tested chart symbol
at start (risk `InpNsTesterRiskPercent` / `InpSwTesterRiskPercent`, every other setting from the
`InpNs*` / `InpSw*` defaults). Either one forces `g_AutoStrategyActive` on, like
`InpTesterAutoTrade`. Night Scalp's GMT session window needs the broker's server-minus-GMT offset,
which `TimeGMT()` does not give inside the tester -- set **`InpNsTesterGmtOffsetHours`** to your
broker's offset (commonly 2 in winter, 3 in summer). Run Night Scalp on M1-M15 "Every tick based
on real ticks" so the spread filter sees real spreads; Swing reads D1/H4 itself, so any chart
period works. Nothing is persisted in the tester.

Strategy X Grid (`DEPLOY_STRATEGY_X`) has no equivalent synthesized trigger in this harness (it
has no natural "every N bars" cadence of its own) -- exercise it in Visual Mode by placing pending
orders manually, or by temporarily wiring a one-off call to `HandleDeployStrategyX` yourself for a
scripted scenario.

## Protocol

Same loopback contract as `vps_bridge/README.md` describes for the TCP hop: newline-delimited
JSON, `{"type": "...", "payload": {...}}`, no TLS/HMAC (trust boundary is the local host).

### Outbound (EA -> bridge)

- `ACCOUNT_INFO` — sent once on connect (and again after every reconnect). Matches
  `vps_bridge/src/schemas/accountInfo.schema.ts` (`broker`, `accountId`, `balance`, `equity`,
  `currency`, `leverage`, `server`), plus an additional `symbol` object with the chart symbol's
  specs (`SymbolInfoDouble`: point, tick value/size, volume min/max/step, contract size) and
  current spread. The bridge doesn't schema-validate this direction, so the extra field is safe.
  Since 4.23 it also carries `tradeMode` (`DEMO` / `CONTEST` / `REAL`, from `ACCOUNT_TRADE_MODE`;
  anything unrecognised reports `REAL`) for the app's DEMO / LIVE badge.
  Since 4.20 it also carries `marginSoCall`/`marginSoStopOut`/`marginSoMode` (the broker's
  margin-call and stop-out levels), `limitOrders` (`ACCOUNT_LIMIT_ORDERS`, 0 = no cap) and, in the
  `symbol` block, `stopsLevelPoints` (`SYMBOL_TRADE_STOPS_LEVEL`) -- all read by the app's Max Lot
  ladder sizer (see Max Lot Ladder below).
- `MAX_LOT_LADDER_STATUS` — `ladderId`, `symbol`, `state` (`ACTIVE`/`CLOSED`/`REJECTED`), `placed`,
  `failed`, `filled`, `pending`, `riskPercent`, `killSwitchPaused`, `reason?`
  (`MaxLotLadder.mqh`'s `SendLadderStatus`). Sent when a ladder is placed or refused, whenever its
  fill counts change, and once when it ends. Point-in-time: the bridge does not replay it.
- `TICK` — `symbol`, `bid`, `ask`, `spreadPoints`, `timestamp`, pushed only when bid/ask actually
  changes (an unchanged quote is dropped, not re-sent). Two producers, same payload shape:
  - **the attached chart symbol**, from `OnTick()` — genuinely per-tick;
  - **every `SUBSCRIBE_SYMBOLS` watch-list entry**, from `OnTimer()` at `InpSocketPollMs`
    (default 100ms) via `UpdateWatchedSymbolTicks`. MQL5 fires `OnTick` only for the symbol the EA
    is attached to, so there is no per-tick hook available for the others — polling their already-
    cached quote (`SymbolInfoTick` does no network I/O) is the cheapest way to notice a change.
    This is a platform limit, not a throttle.

  Not one of the bridge-defined message types; the relay forwards whatever `type` the EA sends, so
  this rides the same channel without needing a bridge-side schema change.
- `TRADE_UPDATE` — one per fill, partial close, full close, rejection, or SL/TP modification,
  matching `tradeUpdate.schema.ts`: `orderId`, `ticket`, `status`, `price`, `volume`, `timestamp`,
  plus `tranche` (`"A-Scalp"`/`"B-Structure"`/`"C-Runner"`, omitted when not known -- e.g. an
  early rejection), `profit`/`commission`/`swap` (this specific deal's realized numbers, `0` on
  entry fills), and `latencyMs` (ms from the EA's own `OrderSendAsync` submit to this deal --
  only present for EA-initiated events, i.e. order entries and manual closes; omitted for
  broker/server-triggered events like a TP/SL hit or a Chandelier trail modification, which have
  no corresponding submit to measure from).
- `PONG` — `{}`, sent immediately in reply to the bridge's `PING` (see Inbound below).
- `BASKET_STATUS` — broadcast every `InpBasketStatusIntervalSec` while this EA has at least one
  open position **or** one working order (skipped entirely when it holds neither, to avoid
  needless traffic):
  `totalFloatingPnl` (sum of floating P&L + swap + accrued commission across every position this
  EA owns), `breakevenEnabled`/`breakevenLocked` (GlobalBreakevenManager's current state),
  `breakevenTrailEnabled`/`breakevenTrailStepPips`/`breakevenTrailCoverage` (the trail layered
  on top of it, and whether it covers `"ALL"` or `"HALF"` of the locked legs -- see above),
  `positions` (array of `{ticket, orderId, tranche, symbol, direction, volume, floatingPnl, swap,
  commission, sl, tp}` -- `direction` is `"BUY"`/`"SELL"` and `volume` the position's lots (both
  feed the app's Scale In prefill), `sl`/`tp` are `0` when unset, `orderId` is a grid deploy's
  `deployId` for grid legs (tranche labels become `Grid-L<level>`) or a tranche group's `deployId`
  otherwise, empty for a leg not tracked in either bookkeeping table),
  `pendingOrders`, `pendingTruncated`, `symbolBreakevenClose`, `timestamp`. Like `TICK`, not
  schema-validated by the bridge.

  Three fields describe the **Basket Command Scope** (see below): `basketScope` is the active scope
  as `"EA"` / `"EA_MANUAL"` / `"ALL"`, `basketScopeFloatingPnl` is the same P&L sum taken across
  exactly the positions that scope covers -- the number Global Basket Breakeven, Basket Target and
  Basket Equity Trail actually compare against their thresholds -- and `breakevenThresholdMoney` is
  the threshold Global Basket Breakeven is currently waiting for. `totalFloatingPnl` stays
  EA-owned-only regardless of scope; `basketScopeFloatingPnl` is the one that widens.

  `symbolBreakevenClose` is one entry per symbol currently armed for Symbol Breakeven Auto-Close
  (empty array when none are): `{symbol, flatFloor, spreadMult, pctOfPrice, net, buffer}`. `net` and
  `buffer` are computed fresh on every broadcast from live market data, not cached from arm time --
  `flatFloor`/`spreadMult`/`pctOfPrice` are the slot's snapshotted shape, `net`/`buffer` are what
  those shape parameters currently evaluate to. The app reads this rather than reconstructing the
  buffer arithmetic itself, since it isn't guaranteed to have `SymbolInfo` cached for every symbol a
  position exists on. An EA build older than this field simply omits the key, same "absent means
  none" convention as `pendingOrders` above.

  `tpLadders` is one entry per (symbol, direction) side currently carrying an armed Take-Profit
  Ladder (empty array when none are): `{symbol, direction, levels: [{price, percent, fired}]}`. A
  cleared or fully-fired-through ladder simply drops out of the next frame rather than lingering.
  Same "absent means none" convention against an EA build older than `SET_TP_LADDER`.

  `pendingOrders` is the EA's **working orders** — a grid's legs that haven't filled yet — as
  `{ticket, orderId, tranche, symbol, type, direction, volume, price, sl, tp, gridId?, level?,
  typeTime, expiry}`. `price` is where the order rests (`ORDER_PRICE_OPEN`), i.e. where it would
  fill; `gridId`/`level` are decoded from the leg's magic (`ParseGridMagic`) and present only for
  Strategy X legs, `level` being what `MODIFY_GRID`'s `legVolumes` addresses a leg by;
  `typeTime`/`expiry` are carried for round-trip fidelity rather than display, since
  `TRADE_ACTION_MODIFY` wipes any field it isn't given. The array is capped at
  `InpMaxGridLevels * 4` entries, with `pendingTruncated: true` when that trips. Since 4.23 the
  list follows the Basket Command Scope (`IsCommandableMagic`), the same set `CANCEL_PENDINGS`
  sweeps: an order placed by hand reports `tranche: "Manual"`, another EA's `"Foreign"`, both with
  an empty `orderId`.

  The "or one working order" half of the send condition is what makes a **fully unfilled grid
  visible at all**: such a grid has nothing in `positions`, so before working orders were
  reported this broadcast was suppressed and the app showed nothing. An EA build older than this
  field simply omits both keys, which the bridge and the app both read as "no working orders"
  rather than as an error.
- `AUTO_STRATEGY_STATUS` — `{ active, timestamp }`. Confirms `g_AutoStrategyActive`'s current state
  back to the Dashboard once after every `ENABLE_AUTO_STRATEGY`/`DISABLE_AUTO_STRATEGY` this EA
  processes (see Auto-Strategy toggle below). The bridge caches the latest one per account and
  replays it to newly connecting clients, same as `ACCOUNT_INFO`/`EMERGENCY_HALT`.
- `STRATEGY_DEPLOYS_STATUS` — `{ deploys: [{ deployId, strategy, symbol, state, tradesToday,
  lastReason? }], timestamp }`. Every standing Strategy N (`strategy: "NIGHT_SCALP"`) and Strategy
  S (`"SWING"`) deploy. `state` is `IDLE`, `IN_POSITION`, `OUT_OF_SESSION` (Night Scalp outside its
  window) or `BLOCKED` (spread, rollover, Friday cutoff, emergency halt, AutoTrading off, session
  trade cap, or `"stopping"` -- see `lastReason`). Sent on connect, on every deploy/stop, and on the
  `InpBasketStatusIntervalSec` cadence while any deploy exists. Current state, never a ticket; the
  bridge caches and replays it like `AUTO_STRATEGY_STATUS`.
- `MARKET_WATCH_SYMBOLS` — `{ symbols, count, total, truncated, timestamp }`. Every symbol name the
  broker offers (`SymbolsTotal(false)`/`SymbolName(i, false)` — the full catalogue, not just what's
  currently sitting in this terminal's Market Watch window), sent right after `ACCOUNT_INFO` on
  every fresh connect and again whenever the bridge asks with `GET_MARKET_WATCH_SYMBOLS`. `count` is
  how many names this message carries and `total` how many the broker offers; they differ only when
  the list exceeded `MARKET_WATCH_SYMBOL_LIMIT` (2000), in which case `truncated` is `true` and this
  list is a prefix. Read-only — nothing here selects, modifies or trades a symbol, and it is never
  called from `OnTick`. Backs the app's symbol picker and the bridge's symbol normalization
  (`vps_bridge/src/utils/symbolMapper.ts`).
- `MTF_STRUCTURE` — the structural map of this EA's attached chart symbol: `symbol`, `preset`,
  `macroTf`/`swingTf`/`entryTf`, `requestId`, `onDemand`, `macroBias`/`swingBias`/`entryBias`,
  `macroHigh`/`macroLow`/`macroRangePips`/`macroAtr`, the same four `swing*` fields, `asianValid`,
  `asianComplete`, `asianHigh`/`asianLow`/`asianRangePips`/`asianBars`,
  `asianStartHourGmt`/`asianEndHourGmt`, `serverGmtOffsetMinutes`, `midPrice`, `poiCount`, a `pois`
  array (`kind`, `timeframe`, `price`, `side`, `distancePips`, `near`), and `timestamp`. Sent on a
  new entry-timeframe bar or every `InpMtfBroadcastSeconds` (whichever comes first), and once more
  per `REQUEST_STRUCTURE_ANALYSIS` answered. Read-only — nothing here selects, modifies or trades a
  symbol. See Multi-Timeframe Structure & POI Engine below. Since 4.50 it also carries
  `fvgLookbackBars`, `fvgTimeframes` (the timeframes actually scanned) and an `fvgs` array
  (`timeframe`, `direction`, `top`, `bottom`, `side`, `distancePips`, `sizePips`, `filledPercent`,
  `ageBars`, `near`) — see Fair Value Gaps below. All three are omitted while
  `InpMtfFvgEnabled` is off.

- `STRUCTURE_ANALYSIS_ERROR` — `{ requestId?, symbol, preset, reason, message, retryAfterSeconds?,
  timestamp }`. The EA's explicit answer to a `REQUEST_STRUCTURE_ANALYSIS` it could not satisfy,
  instead of staying silent: `reason` is `DISABLED` (engine off / not initialised),
  `UNKNOWN_SYMBOL`, `THROTTLED` (carries `retryAfterSeconds`) or `NO_HISTORY`. Point-in-time — the
  bridge does not cache or replay it. Read-only.

  It additionally carries the **Indicator Confluence Layer**, all measured on `entryTf`:
  `entryAtr` (the entry-TF ATR, the same reading the macro/swing tiers already report for theirs,
  and the unit every level below is sized in), `vwap`
  plus `vwapUpperBand1`/`vwapLowerBand1`/`vwapUpperBand2`/`vwapLowerBand2` (session VWAP and its
  ±1σ/±2σ bands), `ema9`/`ema21`/`trendStatus`
  (`BULLISH_CROSSOVER`/`BEARISH_CROSSOVER`/`COMPRESSION`/`NEUTRAL`/`UNKNOWN`),
  `stochK`/`stochD`/`stochZone`
  (`OVERBOUGHT`/`OVERSOLD`/`NEUTRAL`/`UNKNOWN`) for Stochastic RSI(14,3,3), and the read derived
  from them: `directionalBias` (`BULLISH`/`BEARISH`/`NEUTRAL`/`UNKNOWN`), `confidence`
  (`LOW`/`MEDIUM`/`HIGH`), `entryZoneLow`/`entryZoneHigh`, `stopLoss`, `takeProfit1`/`takeProfit2`
  (ATR multiples off `entryAtr`) and `invalidationNote`. Every one of these is **optional** — an EA
  build predating this layer omits them and the app renders an explicit "not available" state
  rather than zeroes. The five level fields (`entryZoneLow`/`entryZoneHigh`/`stopLoss`/
  `takeProfit1`/`takeProfit2`) follow the repo's "0 means unset" convention: whenever
  `directionalBias` is anything other than `BULLISH`/`BEARISH` — the indicators disagreed, or there
  is no reading at all — no plan is offered, all five are sent as 0 and `invalidationNote` is
  empty. Read the bias, not the levels, to decide whether a plan exists.

  Unlike the rest of this payload, that layer **is** a suggested trade idea — direction, entry,
  stop and targets — not merely a reference level, and the app labels it as such. What has not
  changed is the enforcement boundary: it is still computed nowhere near `OrderSend`, still read by
  no guard on either side of the bridge, and still reaches the trader only as text on a screen with
  no control that can act on it. There is deliberately no volume-delta/CVD reading here: MT5
  exposes no bid/ask aggressor volume, so any such figure would be a tick-volume proxy presented as
  order flow.

### Inbound (bridge -> EA)

- `PING` — `{}` (or no payload at all), sent every `config.heartbeat.intervalMs` (default 3s, see
  `vps_bridge/src/tcp/tcpBridge.ts`) to every registered terminal. The EA answers with `PONG` and
  also treats this (like any inbound message) as proof the bridge link is alive -- see Disconnect
  Watchdog below.
- `EXECUTE_ORDER` — matches `executeOrder.schema.ts`. **`volume` is ALWAYS a literal lot size** —
  there is no risk-percent interpretation on this message, and no EA input to opt into one. Every
  order-sizing path in the app resolves risk-percent sizing to a literal lot number client-side
  (`android_app`'s `RiskCalculator.calculateLotSize`) before it ever builds this payload, so the
  wire never carries a raw percentage. (An earlier EA build had an `InpVolumeIsRiskPercent` input,
  defaulting to risk-percent, that disagreed with this — a trader's "1 lot" was silently read as
  "1% of account balance" and multi-tranche-split into grossly oversized positions. Removed, not
  defaulted off: a per-terminal input whose saved value can silently drift from what the wire
  protocol means is the hazard, not just its default.) Strategy deploys that genuinely want
  risk-percent sizing (`DEPLOY_STRATEGY_X`/`_Z_VWAP`) carry their own explicit
  `riskPercent`/`totalRiskPercent` field instead — unaffected by this. `InpMaxLotCap` (default 30.0,
  0 = unlimited) remains the hard position-size ceiling; a tranche leg whose share of it exceeds the
  broker's own `SYMBOL_VOLUME_MAX` is split into further same-magic orders (`SplitVolumeForBroker`)
  rather than silently truncated. `stopLoss` is required — the EA independently rejects any order
  missing it, on top of the bridge already enforcing that at the schema level (CLAUDE.md safety
  rule).
- `CLOSE_POSITION` — `{ ticket, reason? }`. Force-closes any position within the **Basket Command
  Scope** (see below) via `OrderSendAsync`, regardless of tranche -- the wire command isn't
  tranche-restricted, but the reference Android UI only ever sends it for Runner (tranche C)
  positions via the "Close Runner" button. A ticket that isn't currently open, or that the scope
  doesn't cover (checked via magic number), is refused with a log line naming the active scope.
- `SET_GLOBAL_BREAKEVEN` — `{ enabled }`. Toggles `GlobalBreakevenManager` on/off at runtime;
  see below for what it does. Persists only for the EA's current run (not written back to
  inputs), so it resets to `InpGlobalBEEnabledDefault` on EA restart. The money **threshold** it
  arms at is not here -- that is `SET_EA_CONFIG`'s `globalBreakeven.thresholdMoney`.
- `SET_GLOBAL_BREAKEVEN_TRAIL` — `{ enabled, stepPips?, coverage? }`. Arms/disarms the fee-inclusive
  trailing stop layered on top of `GlobalBreakevenManager`'s lock; see below for what it does.
  A SEPARATE switch from `SET_GLOBAL_BREAKEVEN`'s own `enabled` -- turning this on has no
  visible effect until the base lock is also on and has actually locked a leg. `stepPips`
  (pips, clamped to `[0.1, 1000]`) is optional; omitted, the EA keeps its current step size
  (`InpGlobalBETrailStepPips`, or whatever a prior call last set). `coverage` (`"ALL"` |
  `"HALF"`) is optional the same way (seeded from `InpGlobalBETrailCoverage`); an unrecognised
  value is logged and ignored. The trail's distance is not on this command -- it is kept as is;
  only `SET_EA_CONFIG`'s `globalBreakevenTrail` group sets it. This is the app's Dashboard quick
  toggle; it writes the same state as that group, so since 3.90 it is **persisted** like it: the
  EA saves the EA_CONFIG snapshot after it and answers with an `EA_CONFIG` (no `requestId`). That
  way a restart can never restore an older value Settings saved over the trader's latest toggle.
  (Unlike `SET_GLOBAL_BREAKEVEN`, which stays session-only.)
- `DEPLOY_MAX_LOT_LADDER` — matches `deployMaxLotLadder.schema.ts` (`ladderId`, `symbol`,
  `direction`, `slPrice`, `riskPercent` 50|100, `lotPerLevel`, `levels[]`, `refPrice`,
  `overrideGuard?`). Handled by `MaxLotLadder.mqh` -- see Max Lot Ladder below.
- `DEPLOY_STRATEGY_X` — matches `deployStrategyX.schema.ts` (`deployId`, `symbol`, `direction`,
  `rangeStart`, `rangeEnd`, `gridLevels`, `outerSL`, `totalRiskPercent`, plus optional `tp1`/`tp2`/
  `tp3`). Handled by `StrategyXGrid.mqh` (see below); `outerSL` is required, same "no SL, no order"
  rule as `EXECUTE_ORDER`, and must clear the entire range on the side implied by `direction`.
  Optional `lotWeights` (EA 3.20+) sets the **lot split**: one positive relative weight per level,
  nearest-market level first (`[1,1,1]` = 33/33/33, `[50,30,20]` = front-loaded). `PlaceGridLevels`
  sizes `lots_i = K * w_i` with `K` chosen so the whole ladder stopping out at `outerSL` still loses
  exactly `totalRiskPercent` of balance, then applies the usual lot cap, lot-step rounding and
  risk-budget cutoff; `InpLotMultiplier` is ignored for that grid. The split is stored on the grid
  (`lotWeightsCsv`, persisted in the grid-state snapshot) so dormant activation and every Scalp Grid
  recycle keep it. A count that doesn't match `gridLevels`, or a non-positive weight, rejects the
  deploy. Omitted = the historical equal-risk-per-level split.
  **Fixed-lot grid** (EA 4.49+): optional `lotPerLevel` (0 < lot <= 1) gives every leg exactly
  that lot; the app chose `gridLevels` as the most legs that fit, and `totalRiskPercent` becomes the
  ceiling. `PlaceGridLevelsFixedLot` places every leg or none: it refuses the whole grid when the lot
  is not a valid broker volume, the lot cap or the staggered-entry cap (`InpTotalVolume`, for the leg
  at market) would shrink it, a leg sits inside the broker stop distance, the summed loss at
  `outerSL` is over the ceiling (0.5% tolerance), every leg filled needs more than the free margin,
  or the broker's order cap would bind. Not combinable with `lotWeights`. Optional `tpParts` 4
  splits the TP buckets into quarters, the last (highest-priced) quarter a runner with no TP; every
  bucket lookup (placement, MODIFY_GRID re-bucketing, the TP1 trigger) reads it. Optional
  `riskTier` `HALF`/`FULL` allows `totalRiskPercent` of exactly 50/100 (otherwise at most 20), needs
  `lotPerLevel` and refuses `gridCycles` > 1; while a FULL grid has any leg live
  (`GridFullTierKillSwitchPaused`) the equity kill-switch skips its trip, as for a FULL Max Lot
  ladder, and re-arms when the grid is gone. All three are persisted in the grid-state snapshot.
- `EXECUTE_ORDER.reanchorStops` (optional, EA 3.30+) — set by the app on a **copy-trade leg bound
  for a different broker** than the one the stops were priced on, together with `price` (the source
  feed's quote). `HandleExecuteOrder` shifts `stopLoss`/`takeProfit` by (this terminal's entry −
  `price`), so the stop *distance* — and the risk the copied lot was sized for — survives a feed
  offset between brokers. Fails closed: no `price`, no local quote, or a shifted stop that lands on
  the wrong side of entry rejects the order rather than sending an un-shifted stop.
- `CANCEL_PENDINGS` — `{}`. Cancels every pending order carrying one of this EA's magic numbers via
  `OrderSendAsync` (`TRADE_ACTION_REMOVE`). Never touches pending orders placed manually or by
  another EA.
- `CANCEL_PENDING_ORDER` — `{ ticket }`. Cancels ONE resting order (`TRADE_ACTION_REMOVE`) inside
  the Basket Command Scope. Refused (logged) for a Strategy X grid leg — the grid owns its levels,
  and Zone Exhaustion re-arm would re-place a leg cancelled from outside; use `MODIFY_GRID` /
  `STOP_STRATEGY_DEPLOY` — and inside the broker's freeze level.
- `MODIFY_PENDING_ORDER` — `{ ticket, price?, sl?, tp?, expiresInMinutes? }`, at least one of the
  optional fields. Every field is read from the live order and only the named ones replaced
  (`TRADE_ACTION_MODIFY` is not a partial update). `sl`/`tp` `0` removes that stop;
  `expiresInMinutes` `0` makes the order GTC, otherwise it expires that many minutes after
  `TimeTradeServer()` — relative because the phone doesn't know the broker's timezone. Validated
  EA-side with a logged reason: entry on the correct side of the market for the order type and
  outside the stops level, SL/TP on the correct side of the (new) entry and outside the stops
  level, the symbol's allowed expiry modes, the freeze level. Grid legs accept `sl`/`tp` only;
  stop-limit orders refuse an entry change.
- `CLOSE_ALL` — `{}`. Force-closes every open position carrying one of this EA's magic numbers,
  reusing the same `ClosePositionAsync` path as `CLOSE_POSITION`.
- `NUKE_ALL` — `{}`. `CANCEL_PENDINGS` + `CLOSE_ALL` in one call — the whole-basket kill switch.
  Scoped to `IsOurMagic()` like every other command here, not the whole account.
- `SET_BASKET_TARGET` — `{ enabled, targetMoney? }`. Arms/disarms an auto-flatten rule: once the
  basket's total floating profit (see `BASKET_STATUS`'s `totalFloatingPnl`) reaches `targetMoney`,
  the EA runs `NUKE_ALL` and disarms itself (one-shot — re-send to arm it again for the next
  basket). `targetMoney` is required and must be positive when `enabled: true`.
- `SET_BASKET_EQUITY_TRAIL` — `{ enabled, trailMoney? }`. Tracks the basket's floating-profit
  high-water mark while armed; once profit has been positive and then gives back `trailMoney` from
  that peak, runs `NUKE_ALL` and disarms itself (one-shot, same as above). The Chandelier trail's
  "only ever tighten" logic, applied to basket money instead of one position's price.
- `SCALE_OUT` — `{ percent }` (0–100]. One-shot: partially closes `percent`% of every open
  position's volume immediately. A leg whose scaled volume would round below the broker's volume
  minimum is closed in full instead of left as a no-op partial; only skipped when the broker
  reports no usable volume minimum for the symbol at all. The `ACK` this command gets only means
  it reached the terminal — the EA follows up with one `SCALE_OUT_RESULT` broadcast per command
  reporting what actually happened: `{ percent, matched, submitted, belowMinimum, submitFailed,
  timestamp }`, where `matched` always equals `submitted + belowMinimum + submitFailed`.
- `CLOSE_POSITIONS` — `{ tickets: [..1–50 unique ids], reason? }`. One-shot: fully closes exactly
  the named tickets. Backs the app's per-pair "Close Top / Bottom N" control, which ranks one
  symbol's legs by **entry price** (not by $ P/L) and sends the tickets the trader confirmed. The EA
  deliberately does not re-rank — a leg that filled in the meantime is never closed by surprise, and
  a ticket already gone is reported, not retargeted. Per ticket it applies `CLOSE_POSITION`'s scope
  check and skips rescue-adopted legs like `CLOSE_ALL`. Follows up with one `CLOSE_POSITIONS_RESULT`
  broadcast: `{ requested, submitted, notFound, refusedScope, skippedRescue, submitFailed,
  timestamp }`, where `requested` always equals the sum of the other five counts.
- `SET_TIME_EXIT_RULE` — `{ enabled, maxMinutesOpen? }`. A standing rule (not one-shot): every
  position of ours older than `maxMinutesOpen` gets force-closed on its own, independently of every
  other position's age or the basket's total profit. `maxMinutesOpen` is required and must be
  positive when `enabled: true`.
- `SET_SYMBOL_BREAKEVEN_CLOSE` — `{ symbol, enabled, flatFloor?, spreadMult?, pctOfPrice? }`. Arms
  or disarms a per-symbol auto-flatten rule: once that symbol's combined floating profit (see
  `ComputeSymbolFloatingProfit`, the per-symbol sibling of `ComputeBasketFloatingProfit`) clears a
  buffer above zero, the EA closes every position on that symbol only (`CloseAllPositionsForSymbol`,
  never `NUKE_ALL`, which is basket-wide) and disarms itself for that symbol (one-shot — re-send to
  arm the next time). The three optional fields override this build's `InpSymbolBreakevenClose*`
  defaults for this one arming only, and are **snapshotted into the slot at arm time** — a later
  change to the EA's own defaults, or to another arming, can never retroactively change what an
  already-armed slot is watching for. `flatFloor` must be positive; `spreadMult` and `pctOfPrice` are
  each clamped to a `const` ceiling (not an `input`, so it cannot be raised by tuning) and may be `0`
  to disable that term. See the Basket & Execution Control Tools section below for the buffer's shape
  and why a flat number cannot work across asset classes.
- `MODIFY_SL_TP` — granular TP/SL modification, one-shot, three mutually exclusive scopes picked
  by which fields are present:
  - `{ ticket, sl?, tp? }` — one position, absolute price. Requires `sl` and/or `tp`.
  - `{ orderId, sl?, tp? }` — every leg of one grid deploy or tranche group (`orderId` matches
    `BASKET_STATUS`'s per-position `orderId`), absolute price. A group's legs always share one
    symbol, so one absolute price is meaningful for the whole group.
  - `{ slPips?, tpPips? }` (neither `ticket` nor `orderId`) — every position within the **Basket
    Command Scope**, distance from each position's OWN entry price rather than one shared price,
    since positions can be on different symbols/directions. Direction-aware (subtracted for BUY,
    added for SELL on `sl`; the reverse for `tp`), using the same broker-normalized `PipSize()` as
    everything else (see "Broker digit normalization" below). The Experts log reports both how many
    positions were submitted for and how many were skipped as out of scope, so "0 positions" can be
    told apart from "nothing was open".

  The `orderId` scope is the one branch that does **not** follow the Basket Command Scope: an
  `orderId` names a grid deploy or tranche group, and only a magic inside this EA's own bands
  carries one, so a hand-opened position has no `orderId` to match.

  Every batch scope (`applyToAll`, `orderId`, and the account-wide "neither" scope) also re-stops
  any matching **resting** order via `TRADE_ACTION_MODIFY`, not just already-open positions -- a
  partially-filled grid or a mixed filled/pending group gets the new SL/TP on every leg. The plain
  single-ticket form does not: it only ever addresses an already-open position.

  Money mode (`mode: "money"`, `slMoney`/`tpMoney`) is per position by default: each position
  gets its own level from its own entry and lots. `moneyBasis: "combined"` (only with `ticket` +
  `applyToAll` + `direction`; refused otherwise) makes the amount the side's **total** instead:
  one shared SL/TP price, placed from the volume-weighted average entry of the matched positions
  (distance = money / (total lots × tickValue / tickSize)), applied to every matched position and
  resting order. It is refused, changing nothing, when that level is already past the current
  bid (BUY) / ask (SELL) -- the side is already beyond the budget, and the trader must see that
  rather than believe the cap was set. The app's "Averages per pair" sheet sends this basis.
  `slMoneySide: "profit"` (default `"loss"`, requires `slMoney`) makes `slMoney` the profit the SL
  **locks in** instead of the loss it caps: same distance, stop on the profit side of the entry.
  It only works once the position/side already shows more than that profit.
- `SET_RUNNER_ISOLATION` — `{ enabled, orderId }`. Arms/disarms the per-grid **Runner Isolation**
  standing rule for the Strategy X grid whose deploy is `orderId` (required even for disarm — the
  rule is per grid; an `orderId` that doesn't name a known grid deploy is rejected). See the
  Strategy X Grid section below for what the rule actually does while armed. Auto-disarms itself
  once the grid has no open legs left and isn't dormant/pending — a Scalp Grid cycle re-arming
  through `RecycleGrid` (or a fresh Distance-Aware Grid Deployment Guard park) also has zero legs
  but keeps the flag, so it resumes protecting runners the moment the next cycle's legs are placed.
  `applyToAll` batches the `ticket` scope across every position on that ticket's own symbol, and
  `direction` (`"BUY"`/`"SELL"`) narrows that batch to one **side**. A hedging account can hold
  both sides of a pair at once and they need opposite stops -- one absolute price cannot be valid
  for both, since a level that protects a long is already breached for a short. Omitted means both
  sides, which is what this command did before the field existed. `direction` without `applyToAll`
  is **refused** rather than ignored: a single ticket and a grid deploy each already have their
  side fixed, so narrowing there would silently match nothing instead of doing what was asked.

  `sl` must be positive when present -- this command can never clear a position's Stop Loss, only
  move it. `ticket` and `orderId` are never both present. Scoped to `IsCommandableMagic()` like
  every other command here, and — same as every command in this section — there is no "all connected
  accounts" scope; each MT5 terminal only ever sees commands routed to it specifically (see
  vps_bridge's `relay.ts`).
- `SET_TP_LADDER` — `{ ticket, direction, mode?, levels }`, `levels` up to 3 entries of
  `{ price? | pips?, percent }`. Arms (or, with `levels: []`, clears) a **Take-Profit Ladder** for
  one hand-opened side: MT5 gives one position exactly one broker-enforced `POSITION_TP`, so this is
  not a second broker order but an EA-side standing rule (`TpLadderManager`) that watches live price
  and, as each unfired level is crossed, closes `percent` of that moment's remaining volume across
  every commandable leg on the side via `ReducePositionByTicket` -- `REDUCE_POSITION`/`SCALE_OUT`'s
  own primitive, just delayed and price-triggered instead of one-shot. Works on netting accounts too,
  since it never needs a second ticket.

  `ticket` identifies the symbol; every commandable leg on that symbol matching `direction` is what
  the ladder covers — the same "one ticket names the symbol/side group" reading `MODIFY_SL_TP`'s
  `applyToAll`+`direction` scope already uses (there is no separate `applyToAll` flag here because
  this command always means that scope, and no `orderId` scope because a grid deploy already has its
  own `tp1`/`tp2`/`tp3` ladder via `MODIFY_GRID`). Levels are resolved against the side's own
  **volume-weighted average entry** — the same figure the app's Positions tab labels "Average entry"
  — so `pips` mode and the correct-side-of-entry check both mean what they look like they mean even
  though the matched legs can each have a different entry. Levels must be strictly monotonic away
  from entry (TP1 nearest, TP3 furthest, each level beyond the last), the same "must clear the whole
  range, in order" discipline `MODIFY_GRID`'s `tp1`/`tp2`/`tp3` buckets already require. `percent`
  values are independent and need not sum to 100 -- volume remaining past the last level simply keeps
  running with whatever SL/TP it already had. `levels` always replaces the WHOLE ladder for the
  scope, never a delta.

  **THE HONEST LIMIT**, same discipline as `SET_SYMBOL_BREAKEVEN_CLOSE`'s own buffer: this is
  bounded but not broker-guaranteed. A price gap or fast market can jump through a level the way it
  can jump through any EA-managed trigger. It does not replace `MODIFY_SL_TP`'s own `tp` field --
  the two are independent, and a single TP set there still closes whatever volume the ladder has
  left, in full, when reached.

  Purely in-memory, same as Symbol Breakeven Auto-Close: an EA restart forgets every armed ladder.
  `BASKET_STATUS`'s `tpLadders` array (only the currently-armed sides, each level's `fired` flag
  included) is how the app tells "still armed" from "the arm was lost" and offers to re-arm, the
  same reconciliation it already runs for `symbolBreakevenClose`.
- `RESET_ZONE` — `{ orderId, level? }`. Manually clears the **Zone Exhaustion Guard**'s
  `is_exhausted`/`rearm_count` state for the Strategy X grid deploy `orderId` names — one specific
  `level` if given, every currently-exhausted level in that grid if omitted — and immediately
  resubmits a fresh pending order at each level actually reset (see the Strategy X Grid section
  below for what "exhausted" means and why a plain flag clear alone wouldn't put an order back).
  `orderId` unknown to this EA's grid registry is rejected, same as `SET_RUNNER_ISOLATION`.
- `SET_GRID_RUN_MODE` — `{ orderId, giveBackEnabled, trailingStop }`. The **"Let it run"** control:
  changes how one live Scalp Grid cycle is allowed to end. `giveBackEnabled: false` suspends that
  grid's give-back exit, so the cycle runs on to its own profit target or the outer SL instead of
  banking a percentage off the peak; `trailingStop` arms (`true`) or disarms (`false`) the
  Chandelier ATR trail for that deployId. Both booleans are
  required — the command replaces the grid's run mode outright, and a half-specified payload would
  leave the app and the EA disagreeing about whether the lock is live.
  Held as a flag (`giveBackSuspended`) rather than by rewriting the deploy's
  `gridTrailGiveBackPercent`, so re-enabling restores the trader's original percent; like
  `runnerIsolation` it belongs to the deploy, so it survives a recycle into the next cycle.
  The two flags are **independent**: the app sends each switch's own value and passes the other
  through unchanged. It used to send "Let it run"'s value as `trailingStop` as well, so turning that
  switch on armed the ATR trail as an invisible side effect — the trail would then re-price the
  grid's stops every `InpChandelierCheckSec` with nothing in the UI saying so.
  **Disarming** (`trailingStop: false`, `DisarmTrailingForDeploy`) stops further tightening and
  leaves every open leg on exactly the stop it already carries — it never rewrites one. This was
  previously refused outright on the grounds that a disarm would mean "widening a stop that is
  already protecting live money", but ceasing to tighten is not widening, and with no disarm at all
  a trail armed once kept moving a grid's stops for the rest of that grid's life. Widening a stop
  remains something only an explicit `MODIFY_GRID`/`MODIFY_SL_TP` can do.
  Scoped strictly to the one named grid; `orderId` unknown to
  this EA's registry is rejected, same as `SET_RUNNER_ISOLATION`.
- `MODIFY_GRID` — `{ orderId, outerSL?, tp1?, tp2?, tp3?, legVolumes?, legPrices? }`. Edits a **live** grid in
  place: the shared outer stop, the three TP bucket prices, and the size of individual resting
  legs. At least one of those must be present. Before this existed, a grid's stop was fixed at
  deploy — the only way to change it was `CANCEL_PENDINGS` plus a fresh `DEPLOY_STRATEGY_X`.

  **The shared stop reaches every leg, filled or not.** `outerSL` is applied to this grid's
  resting orders (`TRADE_ACTION_MODIFY`, via `ModifyPendingOrderStops`) *and* to its open
  positions (`TRADE_ACTION_SLTP`, via `ModifySlTpAsync`), because every leg carries the same stop
  by construction — that is what makes the deploy's equal-dollar-risk sizing hold. Widening it
  therefore raises the risk on legs that already filled, which is why the bridge re-checks the
  grid's combined open + pending risk before forwarding (`risk/gridModifyRiskGuard.ts`) and
  refuses with `GRID_RISK_EXCEEDED`. That code is deliberately **not** overridable.

  Splitting the sweep across orders and positions also settles the modify-vs-fill race: a leg
  that filled between the app's read and this handler's write is missed by the order loop and
  caught by the position loop, so it is covered on whichever side of the race it lands.

  **EA records are written before any broker request**, and that ordering is load-bearing. Four
  paths replay them and would otherwise resurrect the old geometry: `RearmGridLevel` (after a TP
  win, and via `RESET_ZONE`) resubmits from `outerSL`/`legTp`; `ActivateDormantGrid` places a
  parked ladder from `outerSL`/`tp1..3`; `RecycleGrid`'s non-recenter branch reconstructs the
  ladder *from* `outerSL + cycleSlOffset`, so a stale offset would translate the whole grid by the
  SL delta; and queued Staggered/TWAP slices carry their own `sl`/`tp` snapshot. `cycleWidth` is
  left alone — the stop moved, the ladder's shape did not. Exhausted levels get their records
  updated too (so a later `RESET_ZONE` re-arms with the new prices) but `is_exhausted` is never
  cleared here — that stays `RESET_ZONE`'s job.

  A **Dormant/Pending** grid is editable and stops after the record update: it has no orders on
  the book, so the new geometry simply applies when price reaches its range and it activates.
  This is the main reason the command is keyed by `orderId` rather than by ticket — a parked grid
  has no tickets to name.

  `legVolumes` (`[{ level, volume }]`) resizes resting legs, addressed by their 0-based level
  rather than ticket. MT5 cannot change a pending order's volume at all — `TRADE_ACTION_MODIFY`
  covers price/SL/TP/expiration only — so each resize is a cancel followed by a re-place at the
  same price, which means the leg gets a **new ticket**. Both halves go out via `OrderSendAsync`,
  which returns before the server has acted, so the re-place is held in a queue
  (`g_gridResizes`, drained by `GridResizeQueueUpdate` from `OnTick`) and fires only once the
  cancellation is *confirmed*. It gives up after `InpGridCycleCloseTimeoutSec`. Volumes are
  normalized and clamped to `InpMaxLotCap` exactly as `PlaceGridLevels` does, and a level outside
  the grid's own `gridLevels` is skipped. If a re-place is refused the ladder is one leg short
  until a re-arm or redeploy — logged loudly, with `g_gridLevels[].lots` deliberately left at the
  old value so a later re-arm restores the intended size.

  `legPrices` (`[{ level, price }]`) re-spaces the grid: it moves individual **resting** legs to
  new entry prices (`RepriceGridLegs`). Unlike a resize this is an in-place
  `TRADE_ACTION_MODIFY`, so the ticket is kept. Each level is checked on its own and skipped with a
  log line if it would sit on the wrong side of the outer stop, across the market (legs are always
  LIMIT orders), or inside the broker's stops level; filled legs are skipped. `g_gridLevels[].price_level`
  is updated first so re-arms and queued resizes re-place at the new price, and
  `cycleWidth`/`cycleSlOffset` are recomputed so a Scalp Grid recycle keeps the new overall width
  (the recycle re-spaces evenly, so uneven custom spacing lasts for the current cycle). A dormant
  grid has no legs yet and ignores `legPrices`. The bridge re-checks combined risk against the
  moved legs before forwarding.

  Rejected when the grid is unknown to this EA's registry — normally restored from the grid-state
  snapshot on the next `OnInit` after an EA restart (see "Grid State Persistence" below), so this
  now only bites when no snapshot exists to restore from (first run after upgrading, the snapshot
  file was deleted, or a crash landed between two periodic saves and orphaned a deploy that was
  never written) — when the equity kill-switch is latched, and when
  the grid is mid-cycle-close (`closingCycle`): its legs are already being torn down and anything
  written would be overwritten by the recycle. `outerSL` must be positive — a grid's stop can be
  moved but never cleared — and must clear the *entire* ladder on the correct side, the same
  invariant `HandleDeployStrategyX` enforces at deploy. Stops closer to a leg than the broker's
  `SYMBOL_TRADE_STOPS_LEVEL` are skipped rather than submitted, and every failure logs
  `res.retcode` alongside `GetLastError()` so an invalid stop is distinguishable from a
  `SYMBOL_TRADE_FREEZE_LEVEL` refusal.
- `DEPLOY_STRATEGY_N_NIGHT_SCALP` — `{ deployId, symbol, totalRiskPercent, timeframe?,
  sessionStartHourGmt?, sessionEndHourGmt?, maxSpreadPips?, takeProfitPips?, stopLossAtrMult?,
  maxTradesPerSession?, adxMax?, trailingStop? }` → `HandleDeployStrategyNNightScalp`
  (`StrategyN_NightScalp.mqh`). Arms a standing, persisted night-session scalp (see Trading model).
  Each omitted optional falls back to its `InpNs*` default. Refused with `TRADE_UPDATE` `REJECTED`
  on an emergency halt, AutoTrading off, an unknown symbol, a duplicate `deployId`, out-of-range
  values, or failed indicator handles. Acceptance shows up as the deploy appearing in
  `STRATEGY_DEPLOYS_STATUS`.
- `DEPLOY_STRATEGY_S_SWING` — `{ deployId, symbol, totalRiskPercent, rewardRiskRatio?,
  atrSlMultiplier?, adxMin?, maxHoldDays?, trailingStop? }` → `HandleDeployStrategySSwing`
  (`StrategyS_Swing.mqh`). Same refusal and acknowledgement rules as Night Scalp.
- `STOP_STRATEGY_DEPLOY` — `{ deployId, closePositions? }` → `HandleStopStrategyDeploy`. Ends a
  Strategy N/S deploy (Z VWAP and Grid deploys are not affected). Without `closePositions` the
  deploy is removed immediately and any open position keeps its broker-side SL/TP. With
  `closePositions: true` the position is ordered closed and the deploy stays listed as
  `BLOCKED`/`"stopping"` until it is flat, so the closing deal still reports under its deployId.
- **`trailingStop`** (optional, on `DEPLOY_STRATEGY_X` / `_Z_VWAP` / `_N_NIGHT_SCALP` /
  `_S_SWING`) — arms the
  **Chandelier ATR trailing stop** for that deploy's positions. Same maths the C-Runner tranche
  has always used (`ApplyChandelierTrailToTicket`: `highest_high - ATR x InpChandelierATRMult`
  for a BUY, mirrored for a SELL), ratcheting one way only so a stop never loosens.

  Armed **per deploy, keyed by deployId** — not per leg. A grid's legs fill over time, so
  `UpdateChandelierTrail` walks live positions rather than any leg list: a grid with one or two
  legs filled trails exactly those, immediately, with no wait for the rest of the ladder. ATR
  period/multiplier/timeframe stay EA inputs (`InpChandelierATRPeriod`/`ATRMult`/`Timeframe`)
  rather than per-deploy fields. Omitted or false leaves behaviour exactly as before.
- `ACTIVATE_DORMANT_GRID` — `{ orderId }`. **"Trade Anyway"** for a grid this EA parked as
  Dormant/Pending (see the Distance-Aware Grid Deployment Guard below): places every leg now
  instead of waiting for price to reach the range *and* ADX to drop back below
  `InpRegimeAdxTrendThreshold`. `orderId` is the grid's deployId. Rejected with a log if the
  deployId is unknown, and **ignored if the grid is already active** — activating twice would
  stack a second full set of legs on the first. Placing legs while price is still outside the
  range is well-defined: `SubmitGridLevel` picks market-vs-pending per level off the live tick,
  so a range below price simply becomes resting limit orders.
- `RESET_SAFETY_LOCKOUT` — `{}`. Unlatches the equity kill-switch (`g_emergencyHalt`) after a
  `MAX_DRAWDOWN` halt, re-enabling trading without restarting the EA. Runs exactly what `OnInit`
  does: clears the latch **and re-seeds `g_peakEquity` from current equity**, so the next
  `InpMaxAccountDrawdownPercent` is measured from the drawn-down balance rather than the old peak —
  keeping the old peak would put equity back under the floor and re-trip the guard on the next
  tick. Always answered with a `SAFETY_LOCKOUT_CLEARED` broadcast, *including* when the latch was
  already clear, so the command doubles as a way to clear a stale lockout banner left behind by an
  EA that was restarted by hand.
- `ENABLE_AUTO_STRATEGY` / `DISABLE_AUTO_STRATEGY` — `{}`. Arms/disarms `g_AutoStrategyActive` (see
  Auto-Strategy toggle below), then replies with `AUTO_STRATEGY_STATUS`. Disarming also instantly
  clears any in-flight Staggered/TWAP execution queue (Emergency Cancel — see the Strategy X Grid
  section below).
- `GET_MARKET_WATCH_SYMBOLS` — `{}`. Bridge-originated, not from the app: a request for a fresh
  symbol catalogue export, answered with one `MARKET_WATCH_SYMBOLS` line. The bridge only sends it when
  it finds nothing cached for this account (see `vps_bridge/README.md`'s Dynamic Symbol
  Synchronization) — the unprompted export on connect is the normal path.
- `SUBSCRIBE_SYMBOLS` — `{ symbols: [...] }`. Multi-Symbol Price Streaming: which symbols to stream
  live `TICK`/`SYMBOL_INFO` for *in addition to* the attached chart symbol, which `OnTick` streams
  unconditionally and which is therefore skipped if named here.

  **A full snapshot that replaces the watch list wholesale** — `HandleSubscribeSymbols` clears both
  arrays before rebuilding, so the app resends its complete list on every change rather than
  tracking adds/removes, and switching symbols cannot leak a stale watch. The EA starts every
  connection with an empty list, so the app must also resend after each reconnect. Each accepted
  symbol is `SymbolSelect`ed into Market Watch (an unknown one is logged and skipped, not fatal)
  and immediately answered with one `SYMBOL_INFO` and one `TICK`, so a freshly picked symbol shows
  a price without waiting for the next poll.

  Two caps, deliberately different: **`SYMBOL_WATCHLIST_MAX` (32)** bounds how many symbols stream
  quotes, and must stay in lockstep with `vps_bridge/src/schemas/subscribeSymbols.schema.ts`'s
  `maxItems` and the app's `DashboardNotifier.maxWatchedSymbols` — the bridge cap is a hard
  rejection of the whole envelope, not a trim. **`REGIME_WATCHLIST_MAX` (20)** bounds how many of
  those also get a `MarketRegimeAnalyzer`: streaming a quote is one cached read, but each analyzer
  allocates four indicator handles, so only the first 20 entries get a TRENDING/RANGING reading.
  Symbols past that still stream prices; they just feed no trendFlip alert.

- `REQUEST_STRUCTURE_ANALYSIS` — `{ symbol, preset, requestId? }`. Re-runs the structural read on a
  different timeframe preset (`"SWING"`/`"INTRADAY"`/`"SCALP"`). The only analysis message the
  bridge relays here rather than answering itself, because a different preset reads bars the bridge
  has never seen. Answered with one `MTF_STRUCTURE` line echoing `requestId` (or one
  `STRUCTURE_ANALYSIS_ERROR` saying why not), and nothing else — it places no order. An unrecognized preset is rejected and logged, never defaulted. See below.

## Multi-Timeframe Structure & POI Engine

`MtfStructureAnalyzer.mqh` builds a read-only structural map of a symbol across three timeframes
and locates the Points of Interest between them. It places no trades, holds no ticket state,
contains no `OrderSend`/`MqlTradeRequest`, and — unlike `MarketRegimeAnalyzer.mqh`, whose verdict
gates `DEPLOY_STRATEGY_X` — **no guard on either side of the bridge reads its output**. Its
`Update()` call sits outside `OnTick`'s `g_AutoStrategyActive` block on purpose: that gate stops
autonomous *entries*, and this triggers none.

The periodic broadcast always reports on the EA's own attached chart symbol — that's what the
bridge caches per account and replays on connect. An on-demand `REQUEST_STRUCTURE_ANALYSIS` can
target any symbol the broker carries: the app's Structure Map screen lets the trader pick one the
same way `SymbolSelectorWidget` picks one for an order, and the EA `SymbolSelect`s it into Market
Watch before reading its history, the same way `HandleSubscribeSymbols` already does for tick data.
Those on-demand readings are relayed live and never cached.

### Timeframe presets

A closed set, so the app can never ask the terminal to read an arbitrary amount of history.
`MtfResolvePreset` is the single place the mapping lives:

| Preset | Macro | Swing | Entry |
|---|---|---|---|
| `SWING` (default) | D1 | H4 | M15 |
| `INTRADAY` | H4 | M15 | M5 |
| `SCALP` | M15 | M5 | M1 |

The compression/consolidation thresholds are ratios of a timeframe's range to that same
timeframe's ATR, so one multiplier pair serves every preset without retuning.

### Points of interest

| Kind | Derived from | Timeframe |
|---|---|---|
| `SESSION_SWEEP_HIGH` / `SESSION_SWEEP_LOW` | Asian extreme ± `InpMtfSweepBufferPips` | entry |
| `MID_RANGE_EQUILIBRIUM` | midpoint of the union of the macro and swing corridors | swing |
| `HTF_SUPPORT_DEMAND` | the lower of the two corridor floors | macro |
| `HTF_RESISTANCE_SUPPLY` | the higher of the two corridor ceilings | macro |

`side` is `ABOVE`/`BELOW`/`AT` relative to mid price — deliberately never `BUY`/`SELL`, which in
this protocol always means an execution payload.

Both sweep levels are **omitted entirely** when `asianValid` is false (too few entry-timeframe bars
in the window — a symbol that doesn't trade during Asia, a holiday, a thin Sunday open), and
`entryBias` is then `UNKNOWN`. A level at price 0 would be worse than no level.

### Session timezone

The highest-risk part of this file, and worth checking after any broker change. MT5 bar timestamps
(`MqlRates.time`, `iTime`, `iBarShift`) are in **broker server time**, while "the Asian session" is
a GMT concept; broker offsets span GMT+0 to GMT+3 and most shift with DST, so nothing can be
hardcoded.

- With `InpMtfAutoDetectServerOffset` (default), the offset is recomputed on **every** evaluation
  from `TimeCurrent() - TimeGMT()`, snapped to a quarter hour. Recomputing rather than caching at
  `Init` is what lets it survive a DST rollover without an EA restart.
- Otherwise `InpMtfServerGmtOffsetMinutes` is used verbatim.
- The window rolls back a day when today's session hasn't opened yet — without it the London-open
  read, the entire point of the sweep POI, would see a zero-width session every morning.
- The resolved offset is echoed on the wire as `serverGmtOffsetMinutes` and shown in the app's
  Structure Map header. **If that reads wrong for your broker, every session level is shifted by
  hours** — set the manual offset.
- **Strategy Tester:** `TimeGMT()` is derived from the simulated server clock there, so
  auto-detection degenerates toward 0. Set the manual offset when backtesting.

### Inputs

| Input | Default | Purpose |
|---|---|---|
| `InpMtfEnabled` | `true` | master switch |
| `InpMtfDefaultPreset` | `SWING` | preset the periodic broadcast uses |
| `InpMtfMacroBars` | `20` | closed macro-TF bars forming the corridor |
| `InpMtfSwingBars` | `30` | closed swing-TF bars forming the range |
| `InpMtfAtrPeriod` | `14` | ATR period, macro and swing |
| `InpMtfMacroCompressionAtrMult` | `4.0` | macro range ≤ this × macro ATR ⇒ `RANGE_COMPRESSION` |
| `InpMtfSwingConsolidationAtrMult` | `5.0` | swing range ≤ this × swing ATR ⇒ `CONSOLIDATION` |
| `InpMtfAutoDetectServerOffset` | `true` | derive the broker GMT offset at runtime |
| `InpMtfServerGmtOffsetMinutes` | `120` | signed manual offset when auto-detect is off |
| `InpMtfAsianStartHourGmt` | `0` | Asian session open, GMT |
| `InpMtfAsianEndHourGmt` | `7` | Asian session close, GMT (exclusive) |
| `InpMtfSweepBufferPips` | `3.0` | how far beyond the Asian extreme the sweep POI sits |
| `InpMtfSweepLookbackBars` | `8` | entry-TF bars scanned for a sweep-and-revert |
| `InpMtfProximityPips` | `25.0` | POI within this distance of mid price is flagged `near` |
| `InpMtfBroadcastSeconds` | `300` | cadence floor for the periodic broadcast |
| `InpMtfMinManualIntervalSeconds` | `5` | minimum gap between on-demand re-runs |
| `InpMtfMaxSessionBars` | `600` | cap on entry-TF bars read for the session window, and the VWAP day cap |

The bar counts and their multipliers are calibrated together: widening `InpMtfMacroBars` without
raising `InpMtfMacroCompressionAtrMult` silently flips every symbol to `EXPANSION`, because a
longer window spans more ATRs by construction.

### Indicator Confluence Layer

A second, separate reading on the **entry timeframe only**, added on top of the structural map
above. Where the corridors and POIs describe *where price is*, this describes *what the intraday
indicators currently agree on* — and, when they agree, states a direction with an entry, a stop and
two targets.

Be clear about what that means: this is the one part of the structure map that **is** a suggested
trade idea rather than a reference level, and it is presented that way in the app instead of being
dressed up as neutral information. The safety property that matters is unchanged and is a
code-level fact, not a promise in prose — it is computed nowhere near `OrderSend`, **no guard on
either side of the bridge reads it**, and `structure_map_screen_test.dart` mechanically asserts the
screen showing it exposes no control that could submit or pre-fill an order. It informs the
trader's decision; it never takes one.

| Reading | How it is derived |
|---|---|
| `vwap` + four band fields | Session VWAP anchored to the broker day start, from `tick_volume` (`real_volume` is 0 on most FX/CFD feeds), with ±1σ/±2σ bands from the session's own volume-weighted deviation. Includes the still-forming bar — unlike the corridor/EMA/StochRSI reads, which use closed bars only, because a VWAP that ignores the current bar is stale by design. |
| `ema9`/`ema21`/`trendStatus` | `iMA` on the entry TF. `BULLISH_CROSSOVER`/`BEARISH_CROSSOVER` by which EMA leads; `COMPRESSION` when their gap is within `InpMtfEmaCompressionAtrMult` × entry ATR, so a flat market doesn't read as a weak trend. |
| `stochK`/`stochD`/`stochZone` | Stochastic RSI(14,3,3), computed by hand — MT5 has no built-in. `iRSI`, min/max-normalized over the period window, then SMA-smoothed twice (%K, then %D). |
| `directionalBias` + `confidence` | A three-way vote: price vs. VWAP (value), EMA order (trend), StochRSI turning out of an extreme (momentum). A direction needs **at least two votes for it and zero against** — so one dissenting indicator is enough to veto, while an abstention is not. `HIGH` when all three agree, `MEDIUM` on two. `COMPRESSION` and a mid-range StochRSI abstain rather than vote, since neither points anywhere. Anything else is `NEUTRAL`/`LOW`. |
| `entryZone*`/`stopLoss`/`takeProfit1`/`takeProfit2` | ATR multiples off `entryAtr`, so levels scale with the instrument instead of assuming a pip size. The zone sits on the pullback side of mid price (below it for a bullish read, above for a bearish one) rather than straddling it — the plan is to wait for price, not to chase it. Sent as 0 — the repo's "unset" convention — whenever the bias is `NEUTRAL`/`UNKNOWN`. |

There is deliberately **no CVD / volume-delta reading**. It was specified and dropped on purpose:
MT5 exposes no bid/ask aggressor volume, so the only way to produce one is to infer it from tick
volume and bar direction. That is a proxy, and labelling a proxy "order flow" on a screen the
trader makes decisions from is exactly the fabrication the real-data-only rule forbids. Omitting it
is the honest outcome, not an unfinished one.

| Input | Default | Purpose |
|---|---|---|
| `InpMtfEmaFastPeriod` | `9` | fast EMA period |
| `InpMtfEmaSlowPeriod` | `21` | slow EMA period |
| `InpMtfEmaCompressionAtrMult` | `0.15` | EMA gap ≤ this × entry ATR ⇒ `COMPRESSION` |
| `InpMtfVwapBandMult1` | `1.0` | inner VWAP band, in session σ |
| `InpMtfVwapBandMult2` | `2.0` | outer VWAP band, in session σ |
| `InpMtfStochRsiPeriod` | `14` | RSI period feeding the stochastic normalization |
| `InpMtfStochKSmooth` | `3` | %K smoothing, SMA periods |
| `InpMtfStochDSmooth` | `3` | %D smoothing, SMA of %K |
| `InpMtfStochOverbought` | `80.0` | %K/%D at or above this ⇒ `OVERBOUGHT` |
| `InpMtfStochOversold` | `20.0` | %K/%D at or below this ⇒ `OVERSOLD` |
| `InpMtfSlAtrMult` | `1.5` | stop distance, entry-TF ATR multiples |
| `InpMtfTpAtrMult` | `3.0` | first target, entry-TF ATR multiples (second is 2×) |
| `InpMtfEntryZoneAtrMult` | `0.25` | entry-zone half-width, entry-TF ATR multiples |

The indicator handles are lazily created and cached per symbol+timeframe(+period), the same way
the ATR handles above are, so a re-run on a new symbol costs one allocation rather than one per
evaluation.

`InpMtfMaxSessionBars` matters once M1 is the entry timeframe — a 7-hour window is ~28 M15 bars but
~420 M1 bars.

### Fair Value Gaps

Since 4.50 every reading also reports, for each timeframe on its own ladder (independent of the
preset triplet), the **nearest unfilled three-candle fair value gap above price, the nearest below
it**, and — rarely — the one mid price is sitting inside. A **bullish** gap is a third candle whose
low is above the first candle's high; a **bearish** gap is a third candle whose high is below the
first candle's low. `direction` names how that past candle moved; where the gap sits relative to
price is the same geometric `ABOVE`/`BELOW`/`AT` `side` the POIs use, never BUY/SELL.

- **Only closed candles form a gap.** The forming bar can still trade back across the first
  candle's wick before it prints, so it is never treated as a third candle.
- **Fills are tracked through the forming bar.** Every later wick into a gap shrinks it: `top` and
  `bottom` are the *still-unfilled remainder*, `filledPercent` is how much of the original height
  has been traded into, and a gap traded through its far edge disappears. A gap price is trading
  inside therefore usually reads as `BELOW`/`ABOVE` with a small `distancePips` and a non-zero
  `filledPercent`; `AT` only appears when mid price sits within the remainder itself (for example
  half a spread above the bid that printed the bar's high).
- **Noise filter.** Gaps shorter than `InpMtfFvgMinSizeAtrMult` × that timeframe's average true
  range (the last `InpMtfAtrPeriod` closed bars, computed from the bars the scan already copied —
  no extra indicator handle) are ignored.
- **Scanned vs. empty.** `fvgTimeframes` lists only the timeframes that actually had history to
  scan (at least four bars). A configured timeframe missing from it is "not scanned yet", which the
  app shows differently from "scanned, none open". A short series (a young symbol, or one still
  downloading right after attach) is scanned as-is and re-read on the next broadcast.
- **Never fails the reading.** The gaps run after everything else succeeded and are an extra layer:
  a timeframe that can't be read is left out rather than failing the structural map.

Advisory like the POIs: nothing on either side of the bridge reads the gaps for a guard decision,
and nothing here places, modifies or closes anything.

| Input | Default | Purpose |
|---|---|---|
| `InpMtfFvgEnabled` | `true` | report fair value gaps on `MTF_STRUCTURE` (off: the three `fvg*` fields are omitted) |
| `InpMtfFvgTimeframes` | `M5,M15,H1,H4,D1` | comma-separated ladder; allowed `M1`, `M5`, `M15`, `M30`, `H1`, `H4`, `D1`, `W1`, at most 6. Unknown names and extras are skipped with a warning at init; the list is sorted shortest first |
| `InpMtfFvgLookbackBars` | `200` | closed bars scanned per timeframe, clamped to 10–1000 (one `CopyRates` per timeframe per reading) |
| `InpMtfFvgMinSizeAtrMult` | `0.10` | ignore gaps shorter than this × the timeframe's ATR; `0` keeps every gap |

`MN1` is deliberately not allowed: a monthly candle spans weeks, and the trader-typed input must not
be able to make the terminal copy years of history.

### Cost and limitations

`Update()` runs on every `OnTick` but is cheap on all but a handful: a `TimeCurrent()` comparison
first, an `iTime()` call only when the interval hasn't elapsed, and history reads only when a
trigger actually fired. At the 300s default that is at most ~288 evaluations a day.

A series the terminal hasn't downloaded yet makes `CopyRates` return ≤ 0 and starts an async fetch;
that is treated as "warming up" (logged once, retried on the next tick), which is why no history is
touched from `OnInit`.

**The EA analyses only the chart it is attached to.** For a XAUUSD map, attach it to a XAUUSD
chart — the same limitation `MARKET_REGIME` already has. The bridge answers a request for any other
symbol with "unavailable" rather than another instrument's levels.

## Zones

`TradeZones.mqh`. A Zone is a Buy or Sell price band on one symbol. One `DEPLOY_TRADE_ZONE` places an
equal-risk ladder of broker **limit orders** inside it at once (BUY_LIMIT for a Buy zone, SELL_LIMIT
for a Sell zone), every leg sharing the trader's stop loss and take profit. Nothing is sent at market
and nothing waits on a trigger, so a zone keeps working while MT5 is closed.

| Command | Effect |
|---|---|
| `DEPLOY_TRADE_ZONE` | `zoneId` (`tz-` prefix), `symbol`, `direction`, `lowerPrice`, `upperPrice`, **`stopLoss`**, **`takeProfit`**, `totalRiskPercent` (<= 20); optional `tranches` (1-5, default 3), `reentries` (0-5), `alert`, `approachPips`, `expiresAt`, `startPaused`. The same `zoneId` replaces a zone that has nothing live |
| `PAUSE_TRADE_ZONE` | cancels the unfilled limits; open positions keep their SL/TP |
| `RESUME_TRADE_ZONE` | re-places the ladder through the same pre-check (not while positions are open) |
| `REMOVE_TRADE_ZONE` | cancels the limits; closes positions only with `closePositions: true`, else the record stays `REMOVING` until flat |

**Geometry.** For a Buy zone the near edge is `upperPrice`, the far edge `lowerPrice`; leg `k` rests at
`upper - k*(upper-lower)/n`. The stop must be strictly beyond the far edge, the take profit beyond the
near edge, and the market must already be outside the zone by at least the broker stop level (else the
deploy is refused with the reason). Each leg risks `totalRiskPercent / n` of balance down to the shared
stop, sized with `MoneyPerPriceUnitLoss`, `ApplyLotCap` and `NormalizeVolume` (floored to the step). The
**whole ladder is refused, never trimmed**, when any leg is under the broker minimum or inside the stop
distance, when the margin of every leg together exceeds free margin, or when it would exceed
`ACCOUNT_LIMIT_ORDERS`. Hedging accounts only.

**Reentries (scalping).** When every position of a fill has closed and every close was at the take
profit, the same ladder is placed again, up to `reentries` times. A stop-loss, a manual close,
`REVERSE_ALL` or the kill-switch ends the zone. The exit kind is read from deal history
(`DEAL_REASON_TP`), so a stop-out whose deal event is late is never mistaken for a win. Only one ladder
is live at a time, so exposure never exceeds `totalRiskPercent`.

**States** (in `TRADE_ZONES_STATUS`): `PENDING`, `APPROACHING` (within `approachPips` of the near edge),
`ACTIVE`, `PAUSED`, `REMOVING`, and the terminal `DONE` / `EXPIRED` / `CANCELLED`. The status is sent on
change, every 2 s while a zone is near price or live, every 15 s otherwise, and **on every connect even
with no zones**: the bridge treats its arrival as "this EA supports Zones".

**Safety.** The kill-switch pauses a zone that never filled and ends one that did; pause, remove, expiry
and a restart only ever cancel, and nothing is re-placed after a restart (a zone whose orders are gone
becomes `CANCELLED`). `MODIFY_PENDING_ORDER` refuses price/expiry edits on zone limits. State is saved to
`MTX_TradeZones_<login>_<magicBase>.json`.

**Magics.** `InpMagicBase + 1600000 + slot*10 + leg` (`MagicBands.mqh`), carved off the top of the Profit
Cycle band (whose magics are `InpProfitCycleMagicOffset + slot`, slot < 50). `TradeZoneBandsValid` turns
Zones off if the magic-offset inputs leave no room. Legs resolve to `orderId = zoneId`, label `Zone-T1`
to `Zone-T5`.

## Max Lot Ladder

`MaxLotLadder.mqh`, driven by the app's Execution tab "Max Lot" mode. The trader picks the pair,
BUY/SELL, Full (lose 100% of balance at the stop) or Half (50%), and types the stop price. The app
sizes the ladder -- minimum-size orders spaced evenly from the market to just short of the stop,
as many as the risk, the free margin, the broker stop-out and the "Max ladder orders" setting
allow -- and sends the exact prices in one `DEPLOY_MAX_LOT_LADDER`. "Last order to SL distance
(pips)" (app-only, default 0) sets how far the deepest order stays from the stop; it can only widen
the broker-minimum gap, so the EA's stop-distance check is unaffected.

The EA does not re-size it. It re-checks against live data and **refuses the whole ladder** (a
`REJECTED` status with the reason) rather than trim it, when:

- the kill-switch lockout is latched, a field is missing, or `riskPercent` is not 50/100;
- the stop is on the wrong side of the market, or any order is inside `SYMBOL_TRADE_STOPS_LEVEL`;
- the loss with every order filled at the stop, using `SYMBOL_TRADE_TICK_VALUE_LOSS`, is above
  `riskPercent` of `ACCOUNT_BALANCE` (plus 0.5% tolerance for tick-value rounding);
- the total `OrderCalcMargin` is above `ACCOUNT_MARGIN_FREE`, or the limits would exceed
  `ACCOUNT_LIMIT_ORDERS`.

`levels[0]` is sent at market, as is any level the price has already moved through; the rest are
GTC `BUY_LIMIT`/`SELL_LIMIT` orders. Every order carries the stop and no take-profit.

**Leftover limits.** As soon as any ladder position closes -- stop, a take-profit the trader added
later, a manual close, a stop-out -- every remaining limit of that ladder is cancelled (retried each
timer pass until none is left), then `CLOSED` is reported.

**Kill-switch exemption (Full only).** While a Full ladder has any position or limit live,
`CheckEquityKillSwitch` skips its trip: the trader chose to risk the whole balance. When the last
Full ladder ends, the switch re-arms from the equity at that moment (`MaxLotRearmKillSwitch`, the
same re-seed `RESET_SAFETY_LOCKOUT` does). Half ladders never pause it. The risk tag is kept per
ladder slot in a terminal global variable (`MTX_MLL_RISK_<login>_<slot>`), so a restart mid-ladder
restores the pause; a ladder found with no tag is treated as Half, leaving the switch armed.

**Magics.** `InpMagicBase + 1800000 + slot*1000 + level` (`MagicBands.mqh`), carved from the top of
the Rescue band. Inside `IsOurMagic`, so CLOSE_ALL, NUKE_ALL and CANCEL_PENDINGS cover ladders.

| Input | Default | Meaning |
|---|---|---|
| `InpMaxLotSlippagePips` | 3 | Max slippage for the ladder's market orders |

## Manual Risk Guard

`ManualRiskGuard.mqh`. Sets the stop loss on positions you open **by hand** (magic 0, from MT5 desktop
or phone) so each **symbol + side** risks at most a set percent of balance. Off by default
(`InpManualRiskGuardEnabled`). Turn it on and set the percent (0.01–100, `InpManualRiskGuardPercent`)
from the app's Settings → EA Tuning, which sends `SET_EA_CONFIG`'s `manualRiskGuard` group. The
change is saved like every other `EA_CONFIG` override.

**One shared stop per group.** All hand-opened positions on one symbol and side share a stop `S`:

```
V = total lots          avg = volume-weighted open price
R = balance × pct / 100 k   = money per 1.0 price move per lot (TICK_VALUE_LOSS / TICK_SIZE)
BUY  S = avg − R / (k·V)        SELL  S = avg + R / (k·V)
```

Because `avg` is volume-weighted, the group loses exactly `R` if `S` is hit. `S` is rounded to the
tick on the tighter side, so the loss is ≤ `R`. Commission and swap are not included.

Example: $10,000 balance, 1% (R = $100), gold (1 lot = $100 per $1):

| You open | Lots | Avg | SL |
|---|---|---|---|
| BUY 0.01 @ 2350.00 | 0.01 | 2350.00 | 2250.00 |
| + BUY 0.50 @ 2355.00 | 0.51 | 2354.90 | 2352.95 on both (loss at SL $99.55) |
| close the 0.50 | 0.01 | 2350.00 | back to 2250.00 |

**Per position:**
- No SL, or an SL looser than `S` → set to `S`.
- A tighter SL **you** set → kept.
- A tighter SL **the guard** set → moved to `S`; that is how it widens back after a partial close.
  The guard remembers its own stops in a terminal global variable per ticket
  (`MTX_MRG_<login>_<ticket>`), so this survives an EA restart.
- **Over budget:** if `S` would be behind the price, or inside the broker's stops/freeze level, the
  SL goes at the closest allowed level. The trade will likely stop out at a loss above the budget.
  The group is reported `OVER_BUDGET`, and from then on its stop is only ever tightened, never walked
  down after a falling price.

**When it runs:** every deal or position change marks it dirty (`OnTradeTransaction`). `OnTimer`
sweeps at most once a second while dirty, and every 5 s regardless. An unconfirmed modify is re-sent
after 5 s. Enabling it, or changing the percent, sweeps immediately.

**Scope:** only magic-0 positions. Not this EA's trades, not other EAs' trades, and not a position
adopted by a live Rescue Hedge (the rescue owns that stop). It only ever writes stop losses: it never
opens or closes a position and never chooses a take profit (an SL modify re-sends whatever TP is
there, or the one the [Manual TP Guard](#manual-tp-guard) has in flight). Turning it off leaves
the stops it wrote where they are.

**Interactions:**
- Breakeven features that tighten a manual stop (Global BE, Panic BE) are respected, because the
  guard didn't write that stop.
- An app `MODIFY_SL_TP` that loosens a manual stop past the budget is pulled back. That is the rule
  being enforced.

**Reported:** `BASKET_STATUS.manualRiskGroups` while enabled (one entry per group: lots, avg entry,
SL, risk and budget in money, state `OK` / `OVER_BUDGET` / `PENDING` / `ERROR`).
`EA_CONFIG.manualRiskGuard` reports `effective` / `seed` / `settable` / `bounds`.

## Manual TP Guard

`ManualTpGuard.mqh`. The take-profit counterpart of the [Manual Risk Guard](#manual-risk-guard):
sets the TP on positions you open **by hand** (magic 0). Off by default (`InpManualTpGuardEnabled`).
Pick the mode and value from the app's Settings → EA Tuning, which sends `SET_EA_CONFIG`'s
`manualTpGuard` group (`enabled`, `mode` `PIPS`/`MONEY`, `pips` 0.1–10000, `money` 0.01–1,000,000).
Seeds: `InpManualTpGuardMode`, `InpManualTpGuardPips`, `InpManualTpGuardMoney`. Both values are kept,
so switching mode loses neither. Saved like every other `EA_CONFIG` override.

**One shared TP per group**, measured from the volume-weighted average entry:

```
V = total lots          avg = volume-weighted open price
k = money per 1.0 price move per lot (TICK_VALUE_PROFIT / TICK_SIZE)
PIPS   BUY T = avg + X·pip            SELL T = avg − X·pip        (pip = PipSize())
MONEY  BUY T = avg + M / (k·V)        SELL T = avg − M / (k·V)
```

In `MONEY` mode the whole group makes exactly `M` at `T`, so adding lots pulls `T` closer and
closing lots pushes it back out. `T` is rounded to the tick on the far side, so profit ≥ target.
Commission and swap are not included. `pip` follows `PipSize()`'s forex convention (10 points on a
3/5-digit quote, 1 point otherwise).

Example: $20 target, gold (1 lot = $100 per $1):

| You open | Lots | Avg | TP |
|---|---|---|---|
| BUY 0.10 @ 2350.00 | 0.10 | 2350.00 | 2352.00 |
| + BUY 0.10 @ 2340.00 | 0.20 | 2345.00 | 2346.00 on both |

**Per position:**
- No TP → set to `T`.
- A TP **the guard** set → moved to `T` whenever `T` moves. Its own TPs are remembered in a
  terminal global variable per ticket (`MTX_MTG_<login>_<ticket>`), so this survives a restart.
- A TP **you** set → always kept. Deleting it hands the trade back to the guard.
- **Beyond price:** if `T` is already behind the price, or inside the broker's stops/freeze level,
  nothing is written (a TP next to the price would just close the trade). The group is reported
  `BEYOND_PRICE` and retried on every sweep.

**When it runs:** same cadence as the Manual Risk Guard, right after it in `OnTimer`.

**Scope:** only magic-0 positions; not this EA's trades, other EAs' trades or rescue-adopted legs.
It only ever writes take profits: it never opens or closes a position and never changes a stop.
Turning it off leaves the TPs it wrote where they are.

**Shared ticket with the risk guard:** an SL/TP modify always carries both values, and the field
not being changed is filled from the position's current value. When one guard has a modify still
in flight, the other guard's request carries that in-flight value, so neither puts back a stale SL
or TP (`ManualRiskPendingSl` / `ManualTpPendingTp`).

**Reported:** `BASKET_STATUS.manualTpGroups` while enabled (one entry per group: lots, avg entry,
TP, profit at TP, count of positions keeping your own TP, state `OK` / `PENDING` / `BEYOND_PRICE` /
`ERROR`). `EA_CONFIG.manualTpGuard` reports `effective` / `seed` / `settable` / `bounds`.

## Close on Reversal

`ReversalGuard.mqh`. Closes a whole symbol + side group **while it is still in profit** once
price starts to turn, instead of riding it back to breakeven or the stop. Off by default
(`InpReversalGuardEnabled`); the app's Settings -> Close on Reversal changes it at runtime
(`SET_EA_CONFIG`'s `reversalGuard` group), persisted like every other override.

**Scope:** every position the Basket Command Scope covers (`IsCommandableMagic`), grouped by
symbol + side. Rescue-adopted legs, rescue hedges and kill-switch hedges are never closed — doing
so would un-hedge the account.

**Rule:** `net = Σ(profit + swap) + 2 × entry commission` (exit commission estimated as equal to
entry). The group **arms** at `net ≥ armMoney` and tracks its peak (kept in a terminal
GlobalVariable, so a restart mid-trade keeps it). An armed group closes in full when either:

- **Giveback** — `net ≤ max(peak × (1 − givebackPercent/100), lockMoney)`. Checked on every chart
  tick and on every 100 ms `OnTimer` pass for all other symbols.
- **Candle** (`candleSignal`) — a new closed `timeframe` bar (`M1` / `M5` / `M15`) breaks against
  the group: a BUY group's bar closes below the previous bar's low as a bearish candle (SELL:
  above its high, bullish), with a body of at least `minBodyPoints`. Only while `net ≥ lockMoney`.

**Floor:** nothing is closed at `net ≤ 0` or below `lockMoney`. If price gaps through the floor
the guard stands aside (`BELOW_FLOOR`) and leaves the trade to its own stop. `lockMoney` must be
below `armMoney`; the EA lowers it (with a note) otherwise. It only ever closes positions — never
opens, never moves a stop, never touches a pending order. A submitted close is retried after 3 s
if the group is still open.

| Input | Default | Bounds |
|---|---|---|
| `InpReversalGuardArmMoney` | 20 | 0.01 – 1000000 |
| `InpReversalGuardGivebackPct` | 40 | 5 – 95 |
| `InpReversalGuardLockMoney` | 5 | 0 – below arm |
| `InpReversalGuardCandleSignal` | true | |
| `InpReversalGuardTimeframe` | M1 | M1 / M5 / M15 |
| `InpReversalGuardMinBodyPoints` | 0 | 0 – 100000 |

**Reported:** `BASKET_STATUS.reversalGroups` while enabled (`symbol`, `side`, `count`, `volume`,
`netMoney`, `armed`, `peakMoney`, `closeAtMoney`, state `WATCHING` / `ARMED` / `CLOSING` /
`BELOW_FLOOR`). `EA_CONFIG.reversalGuard` reports `effective` / `seed` / `settable` / `bounds`.

## Virtual SL/TP

`VirtualSlTp.mqh`. Keeps the SL/TP of a position **inside the EA** instead of on the broker's
server: nothing is drawn on the MT5 chart, and the trail / breakeven / FIBL / Manual Risk and TP
Guard moves stop being trade-server modify requests (the "hyperactive trading" footprint). The EA
watches the live quote itself and closes the position when a level is reached. Off by default
(`InpVirtualSlTpEnabled`); `configs/FTMO_Challenge.set` turns it on. The app's Settings → EA Tuning
sends `SET_EA_CONFIG`'s `virtualSlTp` group (`enabled`); saved like every other `EA_CONFIG`
override and reported in `EA_CONFIG.virtualSlTp` (`effective` / `seed`).

**Scope:** positions opened by hand (magic 0) and the A/B/C legs of an app `EXECUTE_ORDER`
(`IsTrancheMagic`). Grid, Z-VWAP, Profit Cycle, Rescue and kill-switch legs keep their broker-side
stops -- the rescue and kill-switch hedges exist to be a stop that survives the EA.

**How it fits in.** `ModifySlTpAsync` is the one place a position's SL/TP reaches the broker; it
asks `VirtualSlTpRoute` first, so every caller (the app's `MODIFY_SL_TP`, both manual guards, FIBL,
Global Breakeven and its trail, Chandelier on the runner) becomes virtual untouched. The real
broker write is `BrokerModifySlTpAsync`. Code that *reads* a stop to decide something uses
`PositionEffectiveSL/TP` (virtual level if held, else the broker's). A new app order goes out with
no SL/TP; `SendTrancheAsync` registers the levels by the leg's magic and the entry deal binds them
to the new position (`VirtualSlTpBindFill`, with a timer fallback). `EXECUTE_ORDER` still requires
a `stopLoss` -- it sizes the lots -- it just is not sent to the broker.

**Enforcement.** `VirtualSlTpCheck` runs from `OnTimer` (100 ms, every symbol) and `OnTick`. A BUY
is tested on the bid and a SELL on the ask -- the side the close fills on. A hit calls
`ClosePositionAsync`, re-sent every 2 s while the level is still touched and the position still
open. A virtual take profit on tranche A still arms FIBL (`VirtualClosedByTp`; the close carries
no `DEAL_REASON_TP`). No usable quote → nothing is done.

**Per-guard switches.** Each manual guard can also be made virtual on its own, with the master
switch off: `manualRiskGuard.virtual` (`InpManualRiskGuardVirtual`) holds the Manual Risk Guard's
stops here, and `manualTpGuard.virtual` (`InpManualTpGuardVirtual`) holds the Manual TP Guard's take
profits here. The guards pass their switch to `ModifySlTpAsync` as a per-field force, so for example
the TP guard's take profit can stay off the broker (and off the MT5 chart / phone app) while the
risk guard's stop stays broker-side. Switching one on also moves that guard's existing broker
levels into the EA at the same price on its next sweep. The master switch on makes every
in-scope write virtual regardless of the per-guard switches. Both default to `false`, are settable
from the app's guard sections, persisted like every other `EA_CONFIG` override and reported in
`EA_CONFIG.manualRiskGuard` / `EA_CONFIG.manualTpGuard`. The costs below apply to them too.

**The switches only gate creating levels.** A level already held keeps being enforced after its
switch goes off, and a field (SL or TP) that holds one keeps routing its edits here, so switching
it off never strips protection from an open trade. Routing is decided per field: a virtual TP does
not pull a later broker-side SL write into the EA. Levels live in terminal GlobalVariables per ticket
(`MTX_VSL_<login>_<ticket>`, `MTX_VTP_<login>_<ticket>`) and are restored in `OnInit`.

**Existing broker SL/TP:** a position that already carries one keeps it until a level on it is
edited; that edit holds the new level here and clears the broker's copy so two stops never coexist.

**Costs -- read before relying on it:**
- With no broker-side stop a position has **no stop at all while the MT5 terminal or the VPS is
  down**. The equity kill-switch also needs the running EA, so it is no substitute.
- A virtual stop closes at market: in a gap or a fast move it can fill worse than a resting broker
  stop would have.
- The manual guards' broker stops-level checks still apply to the levels they compute (they are
  conservative for a virtual level, not wrong).

**Reported:** `BASKET_STATUS.positions[].sl` / `.tp` carry the **effective** level, plus optional
`slVirtual` / `tpVirtual` booleans (present only when true). An EA build older than the feature
sends neither, which reads as broker-side.

**Demo checklist (no MQL5 compiler in CI -- desk-check plus this):** load `FTMO_Challenge.set` →
open a trade by hand and confirm the chart shows no SL/TP lines and the app shows the levels with
the virtual marker → set SL/TP from the app → move price to a level and confirm the EA closes and
`TRADE_UPDATE CLOSED` reaches the app → restart the EA mid-trade and confirm the levels come back →
switch the feature off and confirm existing levels still fire → on a tranche order confirm a
virtual TP1 arms FIBL on B/C.

## Disconnect Watchdog

Separate from `ConnectBridge`/`TryReconnect`'s own socket-level reconnect loop (which only fires
once the OS actually reports the TCP socket closed/erroring), `CheckBridgeWatchdog` (called every
`OnTimer` tick, `InpSocketPollMs` cadence) catches a **silently dead** link. It tracks
`g_lastBridgeRxTick`, the timestamp of the last inbound message of *any* kind (including the
bridge's own heartbeat `PING`, see above), and applies one of two thresholds depending on whether
the socket currently reports connected:

- **Socket connected but silent** -- the actually-dangerous case, a bridge process that is gone,
  unreachable, or hung without the socket itself noticing. Fires after `InpWatchdogDisconnectSec`
  (default 15s).
- **Socket disconnected and `TryReconnect` is actively retrying** -- e.g. a routine bridge
  restart/redeploy (`git pull && npm install && npm run build` + Scheduled Task bounce, see
  "Updating" in `vps_bridge/README.md`). Given a much longer allowance,
  `InpWatchdogReconnectGraceSec` (default 120s), since `TryReconnect`'s own backoff is already
  handling this case correctly on its own and a routine restart should not cost the trader their
  pending grid orders.

Either way, if `InpWatchdogEnabled` is true, the watchdog fires once per outage (latched via
`g_watchdogTripped`, cleared the moment a message arrives again) once its threshold is exceeded,
and, if `InpWatchdogAutoCancelPending` is true (default), cancels every pending order this EA owns
via the same `CancelAllPendingOrders()` the `CANCEL_PENDINGS` command uses -- e.g. unfilled
Strategy X Grid legs left dangling while the bridge (and therefore the trader's
visibility/control over them) is unreachable. Open positions are never touched by the watchdog,
only pending orders.

## Grid State Persistence

The broker's own positions and pending orders already survive an EA restart (recompile,
remove/reattach, terminal restart); without this, `g_gridDeploys[]`/`g_gridLevels[]`
(`StrategyXGrid.mqh`) did not, since they are otherwise pure in-memory state. That made every live
grid unaddressable after a restart -- `MODIFY_GRID`, TP1 harvesting, breakeven, Zone Exhaustion
re-arm, and recycling all require a registry hit that a restart used to wipe out.

`PersistGridState()` serializes the full grid ladder/cycle state (ladder geometry, `tp1`/`tp2`/
`tp3`, dormant range, Scalp Grid cycle counters and give-back-lock state, per-level Zone Exhaustion
re-arm counters) to a small JSON file, `MTX_GridState_<login>_<magic base>.json`, in the terminal's
`MQL5/Files` sandbox -- one file per `(ACCOUNT_LOGIN, InpMagicBase)`, the same ownership boundary
`IsOurMagic`/`IsGridMagic` already use, so multiple terminals/EAs on one machine never clobber each
other's snapshot. It is called once, unconditionally, from `OnDeinit` (a clean restart always fires
this, so it captures the exact latest state with zero staleness) and periodically from `OnTimer`
(every `InpChandelierCheckSec`, only while at least one grid is deployed) as a safety net for an
unclean crash, bounding the worst-case staleness to that same interval. `EA_CONFIG` runtime tuning
overrides (rescue hedge, kill-switch ceiling, grid breakeven lock) are deliberately **not** part of
this snapshot -- see `RescueHedge.mqh`'s header for why those stay reverting to compiled `Inputs`
values on every restart.

**EXECUTE_ORDER groups** (the A/B/C tranche registry: `g_groups`, `g_tranches`, `g_groupSeq`) are
persisted the same way, to `MTX_GroupState_<login>_<magic base>.json`. `RegisterGroup()` writes it
immediately (a new group id must never be handed out twice, or its magic would be reused), other
changes (tranche added/removed, FIBL applied) set a dirty flag that `OnTimer` flushes, and `OnDeinit`
writes it if dirty. `RestoreGroupState()` runs in `OnInit` and keeps a tranche only if its position
is still open and still carries the magic of the group/tranche the file names; `g_groupSeq` is
restored even when nothing survives. Without this a restart orphaned every open tranche (no CLOSED
update, no FIBL, no C-Runner Chandelier trail) and reissued group 1.

`RestoreGridState()` reads that snapshot back in `OnInit`, before the bridge handshake, and
reconciles it against whatever grid-magic positions/pending orders actually exist live on the
broker at that moment (walking `PositionsTotal()`/`OrdersTotal()`, same pattern
`CancelGridPendings` uses): a persisted deploy with no matching live leg is dropped as
stale/already-closed, **except** a dormant deploy (`isDormant`), which legitimately has zero live
legs by design until price touches its range and is always kept. A live grid-magic leg with no
matching persisted deploy is logged as a loud warning -- it keeps trading on its existing
broker-side SL/TP but stays unaddressable until redeployed (see the "no snapshot to restore from"
cases above). `g_gridSeq` is restored to `max(persisted gridSeq, max(reconciled gridId) + 1)`, so a
freshly registered grid after a restart can never collide with a still-live persisted grid's
magic-number band.

## EA Control Panel

On-chart buttons (`ControlPanel.mqh`) for two things the trader previously needed the Android app or
a remote-desktop session onto the VPS for: resetting the safety lockout, and stopping/restarting
`vps_bridge` itself. Skipped entirely in Strategy Tester -- there is no live bridge process to
control in a backtest, and a `MessageBox` would block on a modal no one is present to click.

- **Reset Safety Lockout** calls the existing `HandleResetSafetyLockout()` directly (the same
  handler `RESET_SAFETY_LOCKOUT` already drives from the app) -- it works even if the bridge
  connection itself is down, since it never touches the socket.
- **Restart Bridge** / **Stop Bridge** write a small command file to the terminal's shared
  `Common\Files` folder (`FILE_COMMON`) rather than controlling the `vps_bridge` Node process
  directly -- MQL5 has no supported way to do that without DLL imports, which this codebase
  deliberately has none of. `vps_bridge/src/supervisor.ts` (opt-in via `npm run supervise` -- see
  `vps_bridge/README.md`'s Bridge Control Panel section) polls that file and owns the actual
  spawn/kill of the bridge process. The panel also reads a status file the supervisor writes back,
  so the on-chart label shows the bridge's last-known state.
- Every button confirms via a native `MessageBox` first: a lockout reset re-enables trading after a
  kill-switch trip, and stopping the bridge disconnects every account currently routed through it,
  not just this terminal's -- both are exactly the kind of consequential, hard-to-reverse action
  CLAUDE.md's "no destructive assumptions" rule exists for.

## Trading model

- **Auto-Strategy toggle** (`g_AutoStrategyActive`, default `InpAutoStrategyActiveDefault`): gates
  every *autonomous* entry-triggering call in `OnTick` -- the Distance-Aware Grid Deployment
  Guard's dormant-grid activation, Strategy Z VWAP's, Strategy N Night Scalp's and Strategy S
  Swing's standing signal evaluation, the
  Staggered/TWAP Execution Engine's slice queue, and the Strategy Tester harness's synthesized
  orders. Toggled at runtime from the Dashboard via `ENABLE_AUTO_STRATEGY`/
  `DISABLE_AUTO_STRATEGY`; does **not** gate manually-triggered commands (`EXECUTE_ORDER`,
  `DEPLOY_STRATEGY_X`, `DEPLOY_STRATEGY_Z_VWAP`) -- those are explicit trader actions handled
  straight from `HandleIncomingMessage`, independent of `OnTick`. The Strategy Tester harness
  forces it active whenever `InpTesterAutoTrade` is armed, since there's no live Dashboard in a
  backtest to send the toggle itself.
- **Lot Splitting**: each `EXECUTE_ORDER` opens up to three simultaneous tranches via
  `OrderSendAsync()`, sized by `InpTrancheA/B/C_Pct` of the risk-derived total lot size:
  - **A — Scalp (TP1)**: closes at the order's `takeProfit`, or 1R off the stop if omitted.
  - **B — Structure (TP2)**: closes at `InpTrancheB_RMultiple` x the SL distance.
  - **C — Runner**: no fixed TP; trailed by the Chandelier Exit module instead.
  Tranches are tracked by encoding `groupId`/`trancheIndex` into each order's magic number
  (`InpMagicBase + groupId*10 + trancheIndex`), so `OnTradeTransaction` can correlate fills and
  closes back to the originating `orderId` without needing a long-lived comment field.
- **Fee-Inclusive Breakeven Lock (FIBL)**: when tranche A closes on its take-profit,
  the EA moves tranches B and C's SL to `Entry + Spread + Commission + Swap + InpFIBL_BufferPips`
  (commission/swap pulled from the position's own deal history, converted to price terms via
  tick value).
- **Chandelier trail**: tranche C's SL trails `Highest High - ATR * mult` (long) / `Lowest Low +
  ATR * mult` (short) over `InpChandelierLookback` bars on `InpChandelierTimeframe`, only ever
  tightening, recomputed every `InpChandelierCheckSec` seconds via the EA's timer (not `OnTick`,
  so it still applies to runners on symbols other than the chart's own). This is the *autonomous*
  Runner closure path.
- **Manual force-close**: the *other* Runner closure path -- a `CLOSE_POSITION` command
  immediately closes any position this EA owns (not just Runners) via `OrderSendAsync`, bypassing
  the Chandelier trail entirely. The two paths are independent; whichever fires first closes the
  position.
- **Position-size cap**: `InpMaxLotCap` is enforced locally regardless of the risk-derived size
  (CLAUDE.md hard limit). `0` means unlimited on **every** sizing path -- `ApplyLotCap` is the one
  place the cap is applied (EXECUTE_ORDER tranches, Strategy X Grid legs and `MODIFY_GRID` resizes,
  Z VWAP). Before that helper existed only the
  EXECUTE_ORDER path honoured `0`; every strategy module did a bare `MathMin(lots, 0)`, so the
  documented "unlimited" setting silently zeroed their lot sizes and each one logged "below broker
  minimum" and never traded.
- **Ownership is bounded on both sides**: `IsOurMagic` accepts `[InpMagicBase, InpMagicBase +
  InpKillSwitchHedgeMagicOffset]` and nothing above it. It used to be open-ended (`>=
  InpMagicBase`), which made any other EA on the account whose magic was numerically larger --
  or a second BridgeEA instance on a higher magic base -- read as this EA's own, so `CLOSE_ALL`,
  `NUKE_ALL` and the equity kill-switch would close or hedge positions this EA never opened.
- **Breakeven sweeps only ever tighten**: `LockAllWinningLegsToBreakeven` (Global Basket
  Breakeven, `PANIC_BREAKEVEN`, Symbol Breakeven SL-Lock) and the grid's TP1 breakeven cascade
  skip any leg whose stop is already tighter than its own fee-inclusive breakeven. Without that
  ratchet, the Global Basket Breakeven sweep -- which re-runs every `InpChandelierCheckSec` while
  the basket sits above its threshold -- kept widening the C-Runner's Chandelier-trailed stop back
  out to breakeven, undoing the trail each time it tightened.
- **Standing-watcher stops scale with the instrument**: Strategy Z VWAP places its stop
  at `MAX(InpZVwapHardSLPips, ATR x InpZVwapSlAtrMult)`. The pip figure alone went through `PipSize()`,
  which reads "15 pips" as `$0.15` on a 2- or 3-digit XAUUSD quote -- inside the spread, so every
  scalp on Z VWAP's own headline instrument was stopped out on entry, and because lots are sized
  from that distance each of those scalps was also oversized. Set the multiplier to `0` to get the
  old bare pip floor back. The same FX-pip conversion is what bit `InpRescueDefaultHedgeSlDistance`
  earlier (see the Rescue Hedge section).
- **Log level**: `InpLogLevel` (`Logging.mqh`, first in the Inputs dialog) decides what reaches
  the terminal's Experts tab. The default, **Errors only**, prints just what needs attention: a
  submit/modify/close that failed, a broker rejection (with its retcode), a command refused for an
  invalid payload, the equity kill-switch firing, the bridge socket failing, or a configuration
  that stops the EA trading (AutoTrading off, a netting account). Raise it to *Errors + warnings*
  (skipped legs, clamped inputs, stale snapshots), *+ info* (lifecycle: connected, deployed, cycle
  closed, rules armed) or *Everything* (per-order housekeeping and analyzer tracing) while
  troubleshooting. Every module logs through `LogError`/`LogWarn`/`LogInfo`/`LogDebug`, and
  `scripts/deskcheck.py` fails the build on a bare `Print()`/`PrintFormat()` anywhere else, so
  nothing can bypass the switch. Replaces `InpProductionMode`, which logged everything by
  default.
- **Broker digit normalization**: `PipSize()` converts a broker's raw `SYMBOL_POINT` into the
  trader-standard pip size (10x point on 3/5-digit brokers -- e.g. Exness-style
  5-digit majors/3-digit JPY pairs -- 1x point on 2/4-digit brokers like FTMO), so "1.0 pip" means
  the same real price move everywhere. `PipsToPoints()` converts a pip distance the other way, into
  the raw point count `MqlTradeRequest.deviation` requires (that field is always in the platform's
  own point units, never pips). `InpSlippagePips`/`InpGridSlippagePips` are pip-denominated inputs
  normalized through it before being used as `deviation`; FIBL's `InpFIBL_BufferPips` already went
  through `PipSize()` directly. Every other stop-loss/take-profit distance reaches the EA as an
  absolute price (computed client-side in the app) rather than a points/pips distance, so no
  further normalization is needed there.
- **GlobalBreakevenManager**: tracks total floating profit (P&L + swap + accrued commission)
  across *every* position this EA owns, spanning all groups/tranches/magic numbers. Once enabled
  (`InpGlobalBEEnabledDefault` or a runtime `SET_GLOBAL_BREAKEVEN`) and that total crosses
  `InpGlobalBEThresholdMoney`, it moves every currently-winning leg's SL to its own
  fee-inclusive breakeven (the same formula FIBL uses, applied basket-wide instead of
  per-group) -- legs still underwater are left alone, since they're what the basket's aggregate
  profit is currently carrying. This is a best-effort "lock in what's winning" policy, not an
  exact "the whole basket mathematically nets to zero no matter what" guarantee -- see the class
  doc comment in `BridgeEA.mq5` for why an exact guarantee isn't attempted. The lock re-arms
  (allowed to trigger again) once total profit gives back more than half the threshold.

  **Global Basket Breakeven Trail** (`InpGlobalBETrailEnabledDefault`/`SET_GLOBAL_BREAKEVEN_TRAIL`,
  off by default) extends this: once a leg's SL has already reached that leg's own
  fee-inclusive breakeven under the lock above, the trail keeps tightening the SAME stop
  further as price runs favorably, using the identical fee-inclusive offset (spread +
  commission + swap + `InpFIBL_BufferPips` buffer) but measured from the CURRENT price instead
  of the entry price (`ComputeFeeInclusiveTrailStop`). It only ever sends a modify once the new
  stop improves on the current one by a full `InpGlobalBETrailStepPips`/`stepPips` step
  (`TrailBreakevenLockedLegsToCurrentPrice`) -- a deliberate throttle so this produces
  occasional, chunky stop moves rather than continuous micro-adjustments that could read as
  hyperactive stop-loss churn to a broker/LP. It never widens a stop and never touches a leg
  that hasn't reached its own breakeven yet, and it is a separate sweep from
  `LockAllWinningLegsToBreakeven` so `PANIC_BREAKEVEN` stays a pure one-shot lock regardless of
  whether the trail is on. **Coverage** (`InpGlobalBETrailCoverage`/`coverage`): `ALL` (default)
  trails every locked leg; `HALF` trails only the OLDEST `ceil(n/2)` locked legs of each
  symbol+direction group (by open time, ticket as tiebreak) and leaves the newer ones parked at
  their breakeven stop with room to run. Oldest-first keeps the trailed set stable between
  sweeps; switching back to `ALL` starts trailing the rest from the next sweep, and switching
  to `HALF` never loosens a stop that was already tightened. **Distance**
  (`InpGlobalBETrailDistancePips`/`distancePips`, default `0`): extra pips between the current
  price and the trailed stop, on top of the fee-inclusive offset -- added in
  `ComputeFeeInclusiveTrailStop` only, so the breakeven lock itself stays exactly fee-inclusive.
  `0` is the original stop, hugging price. With a step `S` and distance `D`, a buy's stop is
  first moved off its breakeven `B` once `bid >= B + offset + D + S`, and lands `offset + D`
  behind price. A move still has to beat the current stop by a full step, so raising the
  distance only delays the next move; it never pulls back a stop that already moved closer.
  All four settings are tunable from the app (Settings -> EA Tuning, `SET_EA_CONFIG`'s
  `globalBreakevenTrail` group -- see below) and persisted.
- **Strategy N Night Scalp** (`StrategyN_NightScalp.mqh`, `DEPLOY_STRATEGY_N_NIGHT_SCALP`): a
  standing mean-reversion scalp for the quiet late-US / Asian session. Once per closed bar on the
  deploy's timeframe (M1/M5/M15, default M5) it requires: the GMT hour inside the session window
  (default 21-02, may wrap past midnight); outside `InpNsRolloverBlackoutMin` either side of server
  midnight; not past `InpNsFridayCutoffHourServer` on Friday, nor on a weekend; spread at or below
  `maxSpreadPips` (**fails closed** -- an unreadable spread blocks the entry); fewer than
  `maxTradesPerSession` entries this session (counted at submit, so server-side rejections can't
  exceed the cap); and ADX below `adxMax`. Signal: close below the lower Bollinger band
  (`InpNsBandsPeriod`/`InpNsBandsDeviation`) with RSI below `InpNsRsiOversold` buys; the mirror
  sells. Hard broker SL at `MAX(ATR x stopLossAtrMult, InpNsMinSlPips)`. Broker TP at the nearer of
  `takeProfitPips` and the band's middle line; skipped if that is within 2x the spread. One
  position per deploy, force-closed at market once the session window ends. GMT is
  `TimeTradeServer() - (TimeTradeServer() - TimeGMT())` rounded to 30 minutes live, and
  `InpNsTesterGmtOffsetHours` in the tester. **This is an original strategy, not a copy of any
  commercial EA; backtest it on your broker's data before running it live.**
- **Strategy S Swing** (`StrategyS_Swing.mqh`, `DEPLOY_STRATEGY_S_SWING`): a standing
  trend-following swing strategy. Once per closed H4 bar: the last closed D1 bar must show
  EMA(`InpSwFastEma`) above EMA(`InpSwSlowEma`) with both rising (or below with both falling) and D1
  ADX at or above `adxMin`. In that trend, an H4 bar whose low touched EMA(`InpSwPullbackEma`) and
  closed back above it, bullish, buys (mirror for sells). SL at `MAX(H4 ATR x atrSlMultiplier,
  beyond the pullback bar's extreme + InpSwSlBufferAtr x ATR)`; TP at `rewardRiskRatio` x that
  distance; force-closed after `maxHoldDays`. No new entries from `InpSwFridayCutoffHourServer` on
  Friday or at the weekend. One position per deploy.

  **Both standing strategies** run only while `g_AutoStrategyActive` is on, re-check
  `g_emergencyHalt` at submit time, size lots through `CalculateLotSize -> ApplyLotCap ->
  NormalizeVolume`, and report fills and closes as `TRADE_UPDATE`s tagged `NSCALP`/`SWING`. Unlike
  Z VWAP their deploys **persist across restarts**: one JSON snapshot
  (`MTX_StandingStrategies_<login>_<InpMagicBase>.json` in `MQL5/Files`) is written on every state
  change, on the `InpChandelierCheckSec` timer as a crash safety net, and on `OnDeinit`. In
  `OnInit` it is restored, revalidated (an entry failing a live deploy's checks is dropped, not
  trusted), and reconciled against live positions by magic. A deploy with no open position is
  kept -- a standing strategy keeps watching while flat -- so only `STOP_STRATEGY_DEPLOY` ends
  one. A live position in either band with no restored deploy is logged as unmanaged and keeps its
  broker-side SL/TP.
- **Strategy X Grid** (`StrategyXGrid.mqh`, `#include`d into `BridgeEA.mq5`): `DEPLOY_STRATEGY_X`
  splits `[rangeStart, rangeEnd]` into `gridLevels` evenly spaced legs, all on the side given by
  the required `direction` field (every leg `BUY`, or every leg `SELL` -- never mixed), and
  submits each one via `OrderSendAsync` -- a market order for whichever level sits within one
  spread of the current price, pending `BUY_LIMIT`/`SELL_LIMIT` orders for the rest.
  `totalRiskPercent` is split evenly across levels by *risk*, not lots (each level's SL distance
  to `outerSL` differs, so an even lot split would give each level a different actual risk),
  reusing the same risk/tick-value lot-size formula as `EXECUTE_ORDER`, then normalized to the
  symbol's volume step/min/max and clamped to `InpMaxLotCap`. `gridLevels` is additionally capped
  at `InpMaxGridLevels` (default 500), a hard local ceiling independent of the bridge schema's own
  bound (which mirrors it).

  Each leg's magic number is `InpMagicBase + InpGridMagicOffset + gridId*1000 + level` — a
  fixed-width base-1000 encoding (`MagicForGridLevel`/`ParseGridMagic`), so `level` must stay in
  `[0, 999]`; `InpMaxGridLevels` must never be raised past 999 without widening this encoding
  first, or a level ≥1000 overflows into the next `gridId`'s digit position and gets decoded as a
  *different* grid's leg (wrong TP1 harvest, wrong cancel, wrong close). This trades away `gridId`
  headroom for `level` headroom: the `[InpGridMagicOffset, 600000)` band is 100000
  wide (narrowed from 400000 when the since-retired averaging-ladder bands were inserted directly
  above Grid), so base-1000 supports ~100 fresh grid deploys (`++g_gridSeq`) per EA session before
  `gridId` itself would collide with the reserved band above it — down from ~400 at the previous 400000-wide
  band and ~4000 at the old base-100 encoding.
  `RecycleGrid` reuses its deploy's `gridId` across cycles rather than incrementing it, so this is
  a *deploy* count, not a cycle count, and resets on every EA restart — not a realistic ceiling for
  normal use.
  Every leg carries `outerSL` as its stop loss -- and because every leg shares that *one* stop,
  `direction` isn't optional or inferred: a `BUY` leg's stop must sit below its entry price and a
  `SELL` leg's must sit above it, so a single shared `outerSL` can only ever be valid for one
  side. The EA rejects any deploy whose `outerSL` isn't strictly beyond the *whole* range on the
  correct side for `direction` (below the range for `BUY`, above it for `SELL`) -- otherwise some
  legs would end up with a stop on the wrong side of their own entry price.
  Grid legs are tracked under their own magic-number range (`InpMagicBase + InpGridMagicOffset +
  gridId*100 + level`) so they don't collide with tranche-group magics, but they still satisfy
  `IsOurMagic()` -- `GlobalBreakevenManager`'s basket-wide profit sweep therefore already includes
  open grid legs automatically, tracking total net grid profit alongside every tranche group with
  no separate mechanism needed.
  **TP1/TP2/TP3 exit ladder** (all optional, independent of each other): levels are bucketed into
  thirds by index -- level `0..gridLevels/3` gets `tp1`, the next third gets `tp2`, the final third
  gets `tp3` (same even-split idea as the Tranche A/B/C lot split) -- and every leg in a bucket
  gets that bucket's price attached as its own order `tp`, enforced by the broker like any other
  take-profit. A bucket left unset keeps running with no fixed take-profit, same as the old
  behaviour (e.g. omitting `tp3` turns the highest-priced third of a `BUY` grid, or lowest third of
  a `SELL` grid, into runners). Since a bucket's legs share one TP, each provided price must clear
  *every* entry in that bucket in the profit direction (above the bucket's highest entry for `BUY`,
  below its lowest for `SELL`) -- same reasoning as `outerSL`, rejected otherwise.
  The first time a `TP1`-bucket leg closes via a genuine broker take-profit fill (`DEAL_REASON_TP`
  -- a stop-out or manual close on that same leg does **not** count), the EA fires a one-shot
  per-grid action: every remaining *currently winning* leg of that grid (not the whole account) has
  its SL moved to its own fee-inclusive breakeven (same `ComputeFeeInclusiveBreakeven` math as
  FIBL; underwater legs are left alone), and the worst `InpGridTP1ClosePct`% (default 50) of that
  grid's remaining legs -- ranked by floating P&L per lot, worst first -- are fully closed. Scoped
  to that one grid's own legs only, never the whole account or every connected account.
  **Runner Isolation** (`SET_RUNNER_ISOLATION`, per grid) is the standing-rule counterpart to that
  one-shot: while armed, every `OnTimer` sweep re-ranks the grid's open legs with the exact same
  floating-P&L-per-lot ordering (`CollectGridLegsRanked`, shared by both paths so "worst" always
  means the same thing), protects the best `InpRunnerProtectPct`% (default 33 -- the best third,
  minimum one leg) as runners, and closes any *worst-ranked* leg whose closable price (bid for a
  BUY, ask for a SELL) has recovered past that leg's own fee-inclusive breakeven
  (`ComputeFeeInclusiveBreakeven`: entry + spread + commission + swap + FIBL buffer) by a further
  `InpRunnerBufferPips` (default 1) -- i.e. it continuously banks small-but-net-positive profits on
  the worst entries as price comes back, while the best entries stay open as runners. A failed or
  slow close is simply retried on the next sweep (same pattern as `SET_TIME_EXIT_RULE`), and the
  rule disarms itself once the grid is empty. Same strict per-grid scope as the TP1 action.
  **Zone Exhaustion Guard** (Max Re-Arm Limit Counter) targets a different failure mode than either
  of the above -- the "Last Trade Trap," where one price level keeps refilling and hitting TP
  indefinitely, each cycle carrying full risk for shrinking edge. Every level independently tracks
  its own win count: the first fill+TP is win #1, and as long as it stays below `InpMaxZoneRearms`
  (default 3), every further genuine TP win at that *same* level (any TP bucket, not just TP1)
  immediately resubmits a fresh pending order at that level's exact price/lots/TP -- a stop-out or
  manual close never counts as a win and never re-arms. The moment a level's win count reaches
  `InpMaxZoneRearms`, it's marked exhausted and stops re-arming; the rest of the grid is unaffected.
  State is scoped per deploy (a fresh `DEPLOY_STRATEGY_X` always starts every level unexhausted --
  see `RESET_ZONE` above for the manual override that clears it mid-deploy instead).
  **Staggered / TWAP Execution Engine** replaces an immediate-market leg's single `OrderSendAsync`
  (`SubmitGridLevel`'s at-market branch -- pending `BUY_LIMIT`/`SELL_LIMIT` legs are untouched,
  they're already non-instant): the level's lot size, capped at `InpTotalVolume` (CLAUDE.md-style
  position-size cap), is sliced into `InpSliceCount` pieces -- Slice #1 fires immediately, the rest
  drip out one every `InpStaggerIntervalSeconds` via `OnTick` (gated behind `g_AutoStrategyActive`
  like every other autonomous entry-triggering call). Before each slice after the first, two safety
  guards re-verify the entry is still sound: the market regime reading is still fresh, and price
  hasn't slipped more than `InpStaggerMaxSlippagePips` from Slice #1's own price -- either guard
  failing (a stale regime just holds and retries next tick; excess slippage cancels the remaining
  queue outright and sends a one-shot `GRID_WARNING`). Toggling Auto-Strategy off
  (`DISABLE_AUTO_STRATEGY`) instantly clears every in-flight queue (Emergency Cancel) -- slices that
  already filled stay filled, only the remainder is stopped.
  **Scalp Grid profit cycle** (`gridTpPercent`, `gridTrailArmPercent` +
  `gridTrailGiveBackPercent`, `gridCycles`, `autoRecenter` -- all optional, all off when absent, so a
  deploy that omits them behaves exactly as it did before) exits on what the grid is worth *as a
  whole*, which none of the mechanics above can express. TP1/TP2/TP3 are per-leg prices the broker
  enforces; `outerSL` is per leg; Runner Isolation harvests individual worst entries. A scalp cycle
  instead closes every leg of one grid at once, so it can bank a net win while several legs are still
  underwater.
  - **Target**: close the grid once `ComputeGridFloatingProfit` -- the per-grid twin of
    `ComputeBasketFloatingProfit`, same P&L + swap + commission formula, narrowed from `IsOurMagic()`
    to `IsGridMagic()` plus a matching `gridId` -- reaches `gridTpPercent` of balance. Scoped to one
    grid, unlike `SET_BASKET_TARGET`, which measures every position the EA owns and flattens all of
    them via `NUKE_ALL`.
  - **Give-back lock**: arms once peak profit clears `gridTrailArmPercent` of balance, then closes the
    grid when it hands back `gridTrailGiveBackPercent` of that peak. Same high-water shape as
    `SET_BASKET_EQUITY_TRAIL`, but per grid and as a percent of peak rather than a fixed money
    give-back, so the allowance scales with how good the cycle got.

    **Floored at the arm level.** The give-back close is suppressed while the grid's profit is under
    `cycleArmMoney` -- the money it took to arm the lock in the first place. Without that floor the
    lock banks whatever is left at the moment it fires, which on a small cycle is routinely a
    fraction of what armed it: the give-back is measured against the *peak*, and nothing measures the
    *result*. A suppression is logged once per cycle. The accepted cost is real: a cycle that slides
    from peak straight through the floor into the red never trips the lock at all, and the outer SL
    becomes the backstop. Use `SET_GRID_RUN_MODE` to suspend the lock entirely for a grid.

  Both percents are re-resolved to money from `AccountInfoDouble(ACCOUNT_BALANCE)` at the start of
  *every* cycle, not once at deploy -- the balance moves as cycles bank, and a target expressed as a
  percent has to move with it.

  Both exits are measured by `GridCycleExitCheck`, driven from two places. `GridProfitUpdate` runs it
  on the same `OnTimer` cadence as `RunnerIsolationUpdate` and the `BasketManager` standing rules,
  and also owns the close/recycle state machine below. `GridProfitFastUpdate` runs it on **every
  `OnTick`** for grids on the EA's own chart symbol: both exits are threshold crossings, and on a
  fast symbol a 5s sample lets a grid run well past the level the trader asked to exit at. Only
  detection is per-tick — the closing-phase straggler retry stays on the timer, since re-issuing
  `CloseGridPositions` at tick rate would be a close-request storm. Grids on other symbols keep the
  `OnTimer` cadence, because an `OnTick` for this chart says nothing about them.

  Because closes are async, the close is a three-phase state machine: `BeginGridCycleClose` latches
  the reason and orders the grid's pendings, staggered queues and legs down; later sweeps retry
  stragglers until `GridIsEmpty` reports zero positions **and** zero pendings under that grid's
  magics (a close still stuck after `InpGridCycleCloseTimeoutSec` gives up and disarms recycling
  rather than looping forever against a rejecting broker); then the cycle is counted, `GRID_CYCLE` is
  broadcast, and the grid is re-armed if cycles remain.

  **Only a Target or Give-back close ever recycles.** `closingCycle` is set solely by
  `BeginGridCycleClose`, and that flag is the entire mechanism separating a banked cycle from every
  other way a grid can empty -- legs stopping out at `outerSL`, a manual `CLOSE_ALL`/`NUKE_ALL`, and
  the equity kill-switch all leave it false, so none of them produces a `GRID_CYCLE` or a redeploy.
  The EA never tries to reconstruct *why* a grid went flat after the fact; it only recognises the
  closes it ordered itself. A grid that empties any other way has its profit cycle disarmed outright,
  specifically so a stale `peakProfit` can't make the give-back test read the drop from peak to zero
  as a give-back and "bank" a wipe-out.

  `RecycleGrid` re-arms through `ArmDormantGrid` rather than calling `PlaceGridLevels` directly, which
  is the point: `DormantGridUpdate` (already gated behind `g_AutoStrategyActive`) sees price touching
  the freshly anchored range on the next tick, re-checks ADX against `InpRegimeAdxTrendThreshold`, and
  activates through the same path a first deploy uses -- so every recycle inherits the auto-strategy
  gate, the trend re-check and the "trend still active" `GRID_WARNING` for free.

  A recycle also broadcasts a `DORMANT` `TRADE_UPDATE` for the deployId, exactly as the first deploy
  does when it registers dormant. Without it the re-armed cycle has no positions, no pendings and no
  broadcast of its own, so from the app a banked cycle looks like the grid vanished; with it, the
  re-armed cycle appears in the Pending & Blocked section with the same "Trade Anyway" override a
  first deploy gets. Idempotent -- the app keys parked deploys by deployId.

  `autoRecenter` slides the ladder onto the live tick, at deploy and again at each recycle, preserving
  the range width and outer-SL offset exactly as sent. Position is re-derived; shape never is. It is a
  rigid translation of the range edges, the shared stop *and* every TP bucket price by one delta, so
  every inequality the deploy validated (stop clears the whole range, each TP clears its bucket) is
  preserved by construction. Two reasons for keeping the shape fixed: per-level lot size is driven by
  `|levelPrice - outerSL|`, so a translation leaves the margin estimate the bridge already approved
  honest; and re-deriving the width from live volatility would silently discard whatever the trader
  hand-tuned in the app. The accepted cost is that across a long recycle chain the original width can
  drift out of step with current volatility -- predictable risk per cycle is worth more, and a trader
  who wants a new width redeploys.

  **The bridge's guards run once.** `checkGridRisk`, `checkGridMarginRequirement`,
  `checkMarketRegimeForGrid` and `checkDailyLossLimit` all fire when the deploy payload arrives and
  never see a recycle. What bounds a recycling grid is local: `InpMaxGridCycles` (a hard ceiling that
  clamps whatever `gridCycles` asked for), the per-activation ADX re-check above, `g_AutoStrategyActive`,
  and `CheckEquityKillSwitch`'s peak-equity floor. Note also that a live grid's in-memory state is
  now snapshotted to disk and restored on the next `OnInit` (see "Grid State Persistence" below),
  so a clean EA restart mid-cycle no longer orphans the legs or loses the cycle. The remaining
  exposure is an unclean crash: state is captured on a periodic `InpChandelierCheckSec` cadence, so
  a crash between two saves can still lose whatever changed in that window (at most a few seconds) —
  a recycling grid widens that window slightly versus a one-shot deploy, but it is no longer the
  restart itself that loses state.

  Reported back as a broadcast-only `GRID_CYCLE` (never app-originated, same status as
  `MARKET_REGIME`/`GRID_WARNING`):
  `{"type":"GRID_CYCLE","payload":{"deployId","gridId","cycle","cyclesTotal","reason":"TARGET"|"TRAIL",
  "realizedProfit","peakProfit","cyclesRemaining","timestamp"}}`. Fired for every completed cycle
  including the last one, so a finished Scalp Grid announces itself rather than going quiet.
- **Basket & Execution Control Tools** (`BasketManager.mqh`, `#include`d into `BridgeEA.mq5`):
  one-shot commands (`CANCEL_PENDINGS`, `CLOSE_ALL`, `NUKE_ALL`, `SCALE_OUT`, `MODIFY_SL_TP`) and
  standing rules evaluated on the same `OnTimer` cadence as `GlobalBreakevenManager`
  (`SET_BASKET_TARGET`, `SET_BASKET_EQUITY_TRAIL`, `SET_TIME_EXIT_RULE`, `SET_SYMBOL_BREAKEVEN_CLOSE`)
  -- see the Protocol section above for each command's payload. Every one of them is scoped to
  `IsOurMagic()`, same as `CLOSE_POSITION` and `GlobalBreakevenManager`: this EA never touches a
  position or pending order it doesn't own, even under `NUKE_ALL`. `SET_BASKET_TARGET` and
  `SET_BASKET_EQUITY_TRAIL` both share the exact same basket-profit calculation as
  `GlobalBreakevenManager` (`ComputeBasketFloatingProfit`, factored out so all three agree on one
  number) and both flatten the whole basket via `NUKE_ALL` when triggered, then disarm themselves --
  re-arm via the same command for the next basket. `SET_TIME_EXIT_RULE` is the one standing rule that
  acts per-position rather than basket-wide: it doesn't disarm itself, and doesn't wait for a profit
  condition -- age alone triggers a close.
  `FLIP_BASKET` from the original design (reversing every position to the opposite side) is **not**
  implemented -- it needs its own SL/sizing rule for the newly-opened reversed positions that hasn't
  been specified yet, deferred until that's defined.

  **Symbol Breakeven Auto-Close** (`SymbolBreakevenCloseManager`, `SET_SYMBOL_BREAKEVEN_CLOSE`) is
  modelled on `SET_BASKET_TARGET` -- one-shot per arming, re-armed by command -- but scoped to one
  symbol and triggered by a buffer rather than a flat target. "Close at breakeven" cannot mean
  "close at zero": `Update()` runs off `OnTimer`, not per tick, so price moves between the check and
  the close; the close itself submits via `OrderSendAsync`, so each leg fills separately, after
  submission; and closing-side commission is not always fully accrued in `GetPositionCommission()`
  until the deal settles. A basket reading exactly `$0.00` can settle below it. The buffer is what
  makes the close land at or above zero in normal conditions:

  ```
  buffer = max(
    flatFloor,                                        // covers unaccrued closing commission
    Σ(spread_i * volume_i * moneyPerPrice_i) * mult,  // real cost of crossing the spread on every leg
    Σ(openPrice_i * pct * volume_i * moneyPerPrice_i) // scale-free floor for when the quoted spread
  )                                                   // is misleadingly tight (crypto, news)
  ```

  where `moneyPerPrice_i = SYMBOL_TRADE_TICK_VALUE / SYMBOL_TRADE_TICK_SIZE` for that leg's symbol,
  and `spread_i` reads live `SYMBOL_ASK - SYMBOL_BID` rather than the broker's reported integer
  `SYMBOL_SPREAD`, which some crypto/CFD symbols leave stuck at `0` -- the same reasoning as
  `RescueFallbackHedgeSlDistance`. This `max()`-of-three-terms shape has been needed twice before in
  this codebase: a flat "150 pips" silently meant $1.50 on gold, and a flat $15 meant nothing on
  BTCUSDc. `InpSymbolBreakevenCloseFlatFloor` / `-SpreadMult` / `-PctOfPrice` are the EA's defaults
  when a `SET_SYMBOL_BREAKEVEN_CLOSE` doesn't override them -- **starting points requiring demo
  validation, not validated values**, stated plainly because this file has paid for shipping
  unvalidated constants twice already.

  **The honest limit.** This buffer makes a loss on the close *unlikely and bounded* -- it does not
  make one *impossible*. A gap in price large enough can still slip past it; nothing here promises
  otherwise, and the app's copy says so at the point of arming rather than only in this file.

  **How big the buffer actually is.** At the default `InpSymbolBreakevenClosePctOfPrice = 0.001` the
  third term is **0.10% of the symbol's notional**, and on any sizeable basket it is the term that
  wins: 1.69 lots of BTCUSDm at 63,016.82, on a symbol where `moneyPerPrice = 1`, gives
  `63,016.82 x 1.69 x 0.001 = $106.50`, not the `$2.00` `flatFloor` suggests. That is by design --
  a scale-free floor has to scale -- but it means the trigger is nowhere near "a couple of dollars
  above zero", and a basket showing `+$21.45` is not close to firing. The EA now reports all three
  terms on `EA_CONFIG` as a read-only `symbolBreakevenDefaults` group so the app can show the real
  figure *before* arming rather than only afterwards via `BASKET_STATUS`'s live `buffer`.

  **This rule CLOSES; it never moves a stop loss.** `SymbolBreakevenCloseManager::Update` calls
  `CloseAllPositionsForSymbol` and touches nothing else -- no `ModifySlTpAsync`, no stop rewrite of
  any kind. In trading vernacular "breakeven" usually means "move the stop to entry", which this is
  not; the features that do that are Global Basket Breakeven (`GlobalBreakevenManager`) and the Grid
  Breakeven Lock (`GridBreakevenUpdate` in `StrategyXGrid.mqh`). The app's control is labelled
  "Close at breakeven", verb first, for exactly this reason.

  **Arming is not persisted.** `SymbolBreakevenCloseManager`'s slot array lives in RAM only -- there
  is no `GlobalVariable`, file, or terminal-state write anywhere in `BasketManager.mqh`. A terminal
  restart, an EA recompile or a reattach to the chart **silently disarms every symbol**, and the
  100-symbol cap refuses a fresh arm with only an Experts-log line. Neither is broadcast. The app
  compensates by recording what it asked for and comparing that against the EA's own reported arm
  list, warning when the two disagree while positions on the symbol are still open (a normal
  one-shot fire leaves none, which is what keeps the warning quiet in the ordinary case).

  **Invariant note.** The EA's standing rule is that a live tuning change may only ever *refuse* a
  future action, never *close* or *open* a position. `SET_SYMBOL_BREAKEVEN_CLOSE` closes -- but so
  does `SET_BASKET_TARGET`; both are explicitly-armed features, not tuning. What keeps the invariant
  intact is that `flatFloor`/`spreadMult`/`pctOfPrice` are snapshotted into the slot at arm time
  (`SymbolBreakevenCloseSlot`), the same discipline `RescueSlot` already applies to every economic
  value it holds: changing the EA's defaults, or another symbol's arming, mid-flight can never alter
  what an already-armed slot is watching for. The buffer's live money VALUE is still recomputed every
  `Update()` from current market data -- freezing that too would defeat the spread/pct terms' whole
  purpose of tracking live slippage risk. `BASKET_STATUS` reports each armed slot's live `net` and
  `buffer` in a new `symbolBreakevenClose` array so the app never has to reconstruct this arithmetic
  from data it may not have cached for every held symbol.

  **The two documented exceptions to the ownership rule** both live in `RescueHedge.mqh`, beside
  each other, and both act only on a position the trader explicitly adopted by arming a Rescue Hedge
  on it -- a hand-opened position (magic 0) always, another EA's position when
  `InpRescueAdoptForeignMagic` is on, or this EA's OWN app-opened tranche leg (EXECUTE_ORDER A/B/C)
  when `InpRescueAdoptOwnTranche` is on. Grid/Z-VWAP/Profit-Cycle legs are never
  adoptable regardless of any flag -- see the Rescue Hedge section below for why. Every gate is
  asserted inside the function rather than trusted to callers:

  - `RescueCloseHost` closes the adopted host **in full**. Gated on the ticket being exactly that
    rescue slot's adopted host, **and** the slot already being in its `RESCUE_CLOSING` phase.
  - `RescueShaveHost` closes **part** of the adopted host, funded by profit the hedge already
    banked (the optional deleveraging step -- see the Rescue Hedge section). Gated on deleveraging
    being enabled for that rescue, the ticket being exactly its adopted host, the slot being
    `RESCUE_ARMED`, **no hedge being live or in flight**, and the volume fitting inside the host.
    That "no hedge live" gate is what keeps it clear of G1: shrinking the host while a hedge sits
    against it would leave the pair net-reversed, so the path simply never opens that window.

  Nothing else in this codebase may close a position it does not own; if a third such path is ever
  needed it belongs beside those two, with its own gates, not scattered.
- **Unmanaged position reporting** (`InpReportUnmanagedPositions`, default on): `SendBasketStatus`'s
  positions loop reports positions the EA does *not* own -- hand-opened trades (magic 0) and other
  EAs' -- flagged `"isManaged":false` with their raw `"magic"`, bounded by `InpMaxUnmanagedReported`.
  This widens **reporting only**, and grants no control by itself. `isManaged` answers "did this EA
  open it" -- provenance, which never changes. Whether a command may WRITE to the position is the
  **Basket Command Scope**'s separate answer (`basketScope` on the same frame): every mutation path
  walks `PositionsTotal()` itself and applies `IsCommandableMagic` there, so widening what is
  reported here still cannot widen what any of them touches. With the scope at its default the app
  can show a hand-opened position (and offer a Rescue Hedge on it) without `NUKE_ALL` being able to
  close it. The pendings loop follows the scope like everything else that acts.

  `totalFloatingPnl` deliberately stays EA-owned-only, whatever the scope is set to
  (`ComputeOwnedFloatingProfit`). `vps_bridge`'s `drawdownGuard.ts` blocks new
  `EXECUTE_ORDER`/`DEPLOY_STRATEGY_X` off that number, so folding a hand-opened loss into it would
  start refusing the trader's own orders citing a drawdown widening basket *control* never asked
  that guard to police. The widened views go in `basketScopeFloatingPnl` (what the basket features
  arm on) and `unmanagedFloatingPnl` / `accountFloatingPnl` (the whole account) instead.
- **`REDUCE_POSITION`** (`BasketManager.mqh`): partially closes ONE named ticket, the per-ticket
  counterpart to basket-wide `SCALE_OUT`. `ScaleOutAll`'s per-position body is factored into
  `ReducePositionByTicket` and both callers share it, so the broker-minimum fallback and its
  Error 4756 handling live in exactly one place. Accepts an EA-owned ticket, or an unmanaged one an
  active rescue has adopted. Also the honest netting-account answer to "reduce this position", where
  a hedge is impossible and an opposite-side order is a partial close anyway. Like `SCALE_OUT`, its
  `ACK` only means the command reached the terminal — the EA follows up with one
  `REDUCE_POSITION_RESULT` broadcast reporting what actually happened: `{ ticket, percent, status,
  timestamp }`, where `status` is one of `SUBMITTED` / `BELOW_MINIMUM` / `SUBMIT_FAILED` /
  `NOT_FOUND` / `REFUSED_SCOPE`.
- **Rescue Hedge** (`RescueHedge.mqh`, `RESCUE_HEDGE` / `RESCUE_STATUS` / `RESCUE_REJECTED`): freezes
  a losing position with an opposite-side hedge, then lets the existing Chandelier trail harvest that
  hedge -- as it profits its stop follows, and a bounce banks it -- until banked profit plus both
  legs' floating P&L reaches a target, at which point both sides close.

  **A hedge does not reduce a loss.** The instant it fills the combined P&L is *frozen* roughly where
  it already was, minus the entry spread, minus the second leg's commission, minus both legs' swap
  for as long as they stay open. On XAUUSD both legs typically carry negative swap. It only improves
  if the harvest cycles bank more than those costs, which requires the market to *oscillate*; in a
  one-way trend it cannot work. Read `RescueHedge.mqh`'s header before changing anything here.

  Guardrails, each a checked precondition returning a human reason rather than a comment: hedge
  volume never exceeds the host's **live** remaining volume with in-flight included (so the pair is
  at worst flat, never net-reversed); the hedge side is *derived*, and the wire payload carries no
  `side`, `volume` or absolute stop price at all, so no message can ask the EA to average down or
  over-hedge; every leg carries a stop from a pip *distance*; hard caps on cycles and hedges; a
  margin fraction, because a hedged pair is not margin-free and a margin call stops out the *losing*
  leg first, leaving the hedge naked; hedging accounts only.

  Notably **not** reused: `ScaleOutAll`'s round-up-to-broker-minimum fallback. Rounding a sub-minimum
  hedge up would breach the volume ceiling whenever the minimum exceeds what remains of the host,
  flipping the pair net-reversed. It refuses to arm instead.

  A "human reason" is only as human as the words in it: `RescueCheckAdoptable`'s foreign-magic
  refusal used to tell the trader to "set `InpRescueAdoptForeignMagic`" -- a compiled input name that
  means nothing on the app side. It now spells out what that toggle does ("adopt positions from other
  EAs") alongside the name, so the reason reads on its own without a trip to the EA's Inputs tab.
  Same fix on `ProfitCycle.mqh`'s `START_PROFIT_CYCLE` guard, which used to name the wire payload's
  own `targetTicket` field back at the trader instead of saying what was actually missing.

  **`InpRescueAdoptOwnTranche` (default off): rescuing this EA's own app-opened tranche legs.**
  `RescueCheckAdoptable`'s blanket `IsOurMagic` refusal has one narrow, opt-in carve-out: an
  EXECUTE_ORDER tranche leg (`IsTrancheMagic`, `magic - InpMagicBase < InpGridMagicOffset`), and
  nothing else EA-owned. Grid, Z VWAP and Profit Cycle legs stay refused
  unconditionally, because they already run their own independent protection (TP1/2/3 ladders,
  Chandelier trail, give-back lock, zone re-arm) -- a second, independent hedge state machine on the
  same ticket is exactly the "two systems fighting over one position" scenario the refusal message
  warns about. A tranche leg, by contrast, carries only FIBL (fee-inclusive breakeven, armed once on
  tranche A's TP1) and the basket-wide `GlobalBreakevenManager` sweep as its automated stop movers, so
  those two are taught to skip a ticket `IsRescueAdoptedTicket` reports as actively managed -- FIBL
  deliberately does NOT mark `fiblApplied` on a skipped leg, since it only ever fires once per group,
  so `RescueFinish` retries it (and force-re-arms `GlobalBreakevenManager`) the moment the rescue
  ends, rather than stranding the leg without either protection. Every basket-wide write path that
  could otherwise reach the same ticket out from under an active rescue -- `MODIFY_SL_TP`'s
  `applyToAll`/orderId-group sweeps, `NUKE_ALL`/`CLOSE_ALL`, `SCALE_OUT`, `REVERSE_ALL`, and
  `SET_TIME_EXIT_RULE`'s auto-close -- gained the same `IsRescueAdoptedTicket` exclusion, mirroring
  the pattern the equity kill-switch's own trip handler already used. `RescueNoticeHostDeal`'s
  `IsOurMagic` early-out is untouched (widening it would swallow a tranche host's own fill dispatch);
  instead its deal-booking body is now a shared `RescueBookHostDeal`, called additively from the
  tranche-fill dispatch in `BridgeEA.mq5` so a tranche-hosted rescue gets the same immediate
  host-vanished/host-trimmed detection a hand-opened host already gets, instead of waiting on
  `RescueEvaluate`'s slower per-tick/per-timer polling.

  Fills are confirmed through `OnTradeTransaction`, never by observing that an order left the active
  list -- an order leaves it on *fill* as well as on cancel, which is a confirmed bug in
  `GridResizeQueueUpdate`. `RescueNoticeHostDeal` runs *before* `OnTradeTransaction`'s `IsOurMagic`
  early-out, since a deal on an adopted host carries magic 0 and is how the EA learns the trader
  closed their position by hand mid-rescue.

  `InpRescueMaxLossMoney` ships **non-zero** (`50`): the EA aborts and flattens the hedge
  automatically once the pair has deteriorated by `50` **from where it stood at ARM** -- that is,
  `RescueNetPnl - baselineNet <= -50`, not the absolute net. The distinction is load-bearing: a host
  is adopted precisely because it is already losing, so the absolute net starts at that loss and an
  absolute comparison against `50` tripped on the first evaluation of every rescue whose host was
  down more than `50` (the hedge was opened by ARM and closed again a tick later). Set it to `0` to
  go back to no automatic abort at all -- the trader is the only stop. It shipped as `0` originally, but a whipsaw market
  (price crossing the stop distance repeatedly without ever running far enough to trail into profit)
  can spend the entire `InpRescueMaxCyclesCeiling` budget as realized hedge losses before that cap
  ever engages -- observed live reaching roughly 14x the original host loss on a single rescue. The
  default hedge stop and re-hedge distances (`InpRescueDefaultHedgeSlDistance`, `InpRescueRehedgeUsd`)
  ship as `15.0`/`7.5` (price distance in the symbol's own quote currency, e.g. USD for XAUUSD) for
  the same reason: too tight a stop sits inside ordinary noise on a symbol like XAUUSD M15 and gets
  picked off by its own initial leg well before the Chandelier trail has a chance to move it into
  profit. These were originally pip-denominated (`150`/`75` pips), but that went through the FX
  `PipsToPoints`/`PipSize` helper, which assumes a forex quote convention -- on a 3-digit XAUUSD
  quote it silently meant `150 pips == $1.50`, well inside normal gold noise, and was observed live
  getting rejected by the broker as `TRADE_RETCODE_INVALID_STOPS` (10016). Both inputs now take a
  plain price distance instead.

  That same failure recurred on `BTCUSDc`: the flat `$15` that replaced the pip conversion was
  tuned for XAUUSD's price scale and is nothing against a five/six-figure BTC quote, and `BTCUSDc`
  reports `SYMBOL_TRADE_STOPS_LEVEL` `0` so `RescueCheckHedgeSl`'s static check didn't catch it
  either -- all 3 hedge submits were rejected as `INVALID_STOPS` before `InpRescueMaxFailedSubmits`
  aborted the rescue. The actual default, `RescueDefaultHedgeSlDistance`, now derives the stop
  distance from the symbol's own ATR using the *same*
  `InpChandelierTimeframe`/`InpChandelierATRPeriod`/`InpChandelierATRMult` config that
  `ArmTrailingForDeploy` then trails the hedge with, so the initial stop and the trail that manages
  it afterward scale off one measurement instead of two unrelated numbers.
  `RescueCheckHedgeSl` also gained a second, symbol-agnostic guard: when `SYMBOL_TRADE_STOPS_LEVEL`
  is `0`, it now refuses up front unless the stop distance is at least `InpRescueMinSlSpreadMult`
  (`5.0`) times the live spread, rather than spending the broker round-trip budget to discover the
  same `INVALID_STOPS` rejection.

  **The fallback scales too.** When ATR cannot be read at all (fresh symbol, insufficient history),
  `RescueFallbackHedgeSlDistance` returns
  `max(price * kRescueFallbackSlPercent, spread * InpRescueMinSlSpreadMult)` — 0.3% of live price,
  floored on the spread multiple. A flat number cannot work here and this file has learned it
  twice: `150 pips` meant `$1.50` on gold, then a flat `$15` meant nothing on BTC. Neither term
  needs price history, which is precisely the situation the fallback exists for, and taking the MAX
  means the fallback can never produce a stop `RescueCheckHedgeSl` is about to refuse — the failure
  mode that left a BTCUSD rescue silently never arming rather than merely badly stopped.
  `kRescueFallbackSlPercent` is a `const`, not an input, for the same reason as every other bound in
  that file. `InpRescueDefaultHedgeSlDistance` (`15.0`) survives only as the last resort for when
  price *and* spread are both unreadable, so the chain always ends in a number.

  **Wire field renamed.** `hedgeSlUsd` → `hedgeSlDistance` on `RESCUE_HEDGE`, and
  `defaultHedgeSlUsd` → `defaultHedgeSlDistance` on `EA_CONFIG`/`SET_EA_CONFIG`. The old name read
  like money at risk and is a price distance — which is exactly why `$15` looked reasonable and was
  inside the spread on BTC. Both old spellings are still **accepted on read** for one release, so a
  version-skewed app and EA cannot silently drop the field and arm a rescue on a stop nobody chose.
  Note that renaming the MT5 `input` resets it to its default on existing chart setups, since MT5
  keys saved inputs by name; this is harmless in practice because the value is now the rarely
  reached last resort rather than the working default.
  `InpRescueMaxConcurrent` ships as `1000` (was `2`), so hedging every manual position on a busy
  account -- see `android_app/README.md`'s "Hedge All" -- is never refused for hitting the
  concurrency ceiling. That button sends one ordinary `ARM` per ticket; there is no bulk wire
  command, so every rescue it starts is independent and gets its own slot.

  **The give-back ratchet** (`InpRescueHarvestGiveBackPct`, `RescueHarvestHedge`): a second, INNER
  harvest timing for the hedge leg, alongside the Chandelier trail above rather than in place of it.
  The trail is H1 ATR(22) x 3.0 below the 22-bar extreme -- $15-25 of give-back on every single
  cycle on gold, a tax the recovery cannot afford, and the reason `harvestMoney` existed as a setting
  for several releases before anything read it. Once a hedge leg's PEAK floating profit clears
  `harvestMoney`, a give-back of `harvestGiveBackPct` off that same peak banks it immediately rather
  than waiting for a stop a full ATR multiple away. Shape and reasoning are the grid's own
  `GridCycleExitCheck`: peak, percentage, and an arm-level FLOOR -- a leg that peaked at 80 and gave
  back 35% would otherwise bank at 52 even though the trader asked to bank no less than 25, so the
  ratchet holds instead of banking under the floor once armed. Both `harvestMoney` and
  `harvestGiveBackPct` at `0` (or either omitted) leaves the trail as the sole harvest timing,
  byte-for-byte the pre-ratchet behaviour. Snapshotted into the rescue's slot at ARM, like every
  other economic value here -- see the governing invariant below.

  **Deleveraging** (`InpRescueDeleverageDefault`, off by default; `RescueShaveHost`,
  `RescueDeleverageUpdate`): an opt-in, per-rescue choice to spend banked hedge profit permanently
  RETIRING part of the HOST while unhedged, instead of only accumulating it against a frozen loss.
  This is the one thing in the whole feature that makes the position smaller rather than merely
  frozen -- and it REALIZES a proportional slice of the loss to do it, so it must be asked for
  rather than assumed. The arithmetic is `ProfitCycle.mqh`'s, reused exactly rather than
  reinvented, because that feature already solved this problem and found both edge rules the hard
  way:

  ```
  shave = hostVolume * cash / floatingLoss
  ```

  Same shape as `ProfitCycle.mqh`'s own worked example: 1.00 lot floating -$100, a $10 harvest banked
  at the default 80% reinvest ratio credits $8 to the buffer; that buys `1.00 * 8 / 100 = 0.08` lots,
  realizing -$8 of the floating loss, while the withheld $2 stays reserved as realized equity rather
  than being spent. Same buffer/final-close rules as `ProfitCycle.mqh`: a shave that rounds to
  nothing under `SYMBOL_VOLUME_MIN` **holds the cash rather than rounding up** (`RescueDeleverageUpdate`'s buffer
  branch) -- closing the broker minimum anyway would realize more loss than the harvest funded --
  and the last sub-minimum remainder gets a FINAL-CLOSE exception once the buffered cash actually
  covers it, since a position never reaches exactly 0.00 lots on its own. `deleverageReinvestPct`
  caps at `kRescueMaxReinvestPct` (`95`), matching `ProfitCycle.mqh`'s own `kPcMaxReinvestRatio`
  reasoning: a cycle that spends everything it earns never banks anything.

  `RescueShaveHost` is the codebase's **second** documented exception to the ownership rule (see
  above, beside `RescueCloseHost`), gated on all five conditions inside the function itself:
  deleveraging enabled for this rescue, the ticket matching exactly this rescue's adopted host,
  the slot being `RESCUE_ARMED`, no hedge live or in flight, and the shave volume fitting inside
  what the host still holds. "No hedge live" is what keeps a shave clear of G1 -- shrinking the host
  while a hedge sits against it would leave the pair net-reversed, so the path simply never opens
  that window. `RescueDeleverageUpdate` runs BEFORE the re-hedge decision in the same evaluation
  pass, so it is the smaller, post-shave host that gets re-hedged when price turns again; if a shave
  is in flight, that same pass skips re-hedging entirely rather than sizing a new hedge off a
  pre-shave volume `RescueHostVolume` hasn't caught up to yet.

  A rescue's `net` figure must count `realizedHostPnl` alongside banked hedge profit
  (`RescueNetPnl`), or a shave would make `net` jump upward by exactly the shaved amount -- looking
  like free progress -- instead of moving by roughly zero, which is what actually happened: floating
  loss became realized loss, and the account genuinely is that much closer to flat only by whatever
  the harvest, not the shave, contributed. `RESCUE_STATUS` reports `hedgePeak`, `harvestArmed`,
  `creditBuffer`, `shavedVolume` and `lossRealized` alongside it, so the app can show the shave as
  what it costs rather than presenting it as pure recovery.
- **`SET_EA_CONFIG` / `EA_CONFIG`** -- runtime tuning from the app's Settings tab, so changing a
  rescue parameter no longer means MetaEditor, a recompile and a re-attach.

  MQL5 `input` variables are **read-only at runtime**, so nothing here sets an input. Each tunable
  input *seeds* a mutable `g_rescue*` global in `OnInit` (`RescueInitConfig`) and every read site
  uses the global -- the same arrangement `g_maxDrawdownPercent` already uses for the equity
  kill-switch ceiling, down to its rule: **read the `g_` global, never the `Inp` input**. Every
  clamp bound is a `const`, deliberately *not* an input, exactly as `BridgeEA.mq5` says of
  `kMinDrawdownPercent`/`kMaxDrawdownPercentCeiling` ("the bound itself is deliberately still not an
  input -- that is the part that must stay non-negotiable"). A bound that were an input could be
  widened from the wire, which defeats the point.

  **The governing invariant: a live tuning change may only ever REFUSE a future action; it may never
  CLOSE or OPEN a position.** That is what decides what reaches a *running* rescue:

  | | Applies to running rescues | Why |
  |---|---|---|
  | `maxConcurrent`, `maxHedgesCeiling` | yes, live | only ever refuse a new arm / a new hedge submit; neither caller of `RescueCheckCycleBudget` closes anything |
  | `maxCyclesCeiling` | **lowering only** | lowering merely stops re-hedging. Raising is *not* propagated -- the trader agreed to that budget at arm time, and silently extending it would spend money they had capped |
  | everything else | no, next arm onwards | snapshotted into the slot at ARM. `maxLossMoney` above all: tightening an abort *closes both legs*, which must never be a side effect of editing a setting |

  `rehedgeUsd` was the one economic parameter still read live each evaluation. Harmless while it
  could only change with a recompile, but once settable over the wire, narrowing it mid-rescue would
  have *opened* a hedge on a running rescue -- so it is now snapshotted into
  `RescueSlot.rehedgeDistance` like every other per-rescue value.

  **Not settable, and unrepresentable in the schema rather than merely validated** (same technique
  that keeps `side`/`volume` off `RESCUE_HEDGE`): `magicOffset` -- live hedges carry magics derived
  from it, so changing it at runtime makes every open leg unrecognisable to `IsRescueMagic`, leaving
  orphaned positions that still carry stops and that nothing will harvest or flatten;
  `adoptForeignMagic` -- would widen the app's bulk "Hedge All" onto another EA's positions;
  `minSlSpreadMult` -- *is* the guard added after the BTCUSDc `INVALID_STOPS` incident above;
  `maxMarginFraction` -- G9, and the moment a trader most wants to widen it is the moment they must
  not. All are still *reported* by `EA_CONFIG`, so the app shows the complete effective config
  rather than only the parts it can change.

  **Overrides are persisted** to a small JSON file per (account, magic base) --
  `EaConfigStateFilename()` in `RescueHedge.mqh`, the same one-file-per-EA-instance scheme
  `StrategyXGrid.mqh`'s grid-state snapshot uses. `PersistEaConfigState()` writes it after every
  accepted write; `RestoreEaConfigState()` reads it back in `OnInit`, so an EA restart or recompile
  comes back running what was last set rather than reverting to the Inputs dialog. This does mean
  the Inputs dialog can disagree with what is actually running -- someone reading `15.0` there while
  `40.0` executes. The mitigation is to never let that be silent: `RestoreEaConfigState()` diffs every
  restored field against the Inputs-clamped seed and, wherever any differ, both `Print`s a WARNING
  line per field and raises a standing chart `Comment()` banner naming the count. `EA_CONFIG` carries
  `persisted: true` accordingly, and reports `seed` (the OnInit-clamped input) beside `effective` so
  an override -- restored or freshly written -- is visible as one. It is sent on the connect handshake
  and after every accepted write, echoing the write's `requestId` -- the app settles a change on that
  confirmation, never optimistically.

  `SET_EA_CONFIG` carries nine sibling groups: `rescue` (above), `killSwitch`
  (`maxDrawdownPercent`, `preferHedgeOnTrip`), `gridBreakeven`, `basketScope`, `globalBreakeven`,
  `globalBreakevenTrail` (all below), `manualRiskGuard` (see [Manual Risk Guard](#manual-risk-guard)),
  `manualTpGuard` (see [Manual TP Guard](#manual-tp-guard)) and `virtualSlTp` (see
  [Virtual SL/TP](#virtual-sltp)). A write may target any one of them alone.
- **Basket Command Scope** (`basketScope` on `SET_EA_CONFIG`, `IsCommandableMagic` in
  `BridgeEA.mq5`) -- which positions a basket **command** may write to.

  | field | input | meaning |
  |---|---|---|
  | `includeManual` | `InpManageManualPositions` (false) | act on positions opened BY HAND in the terminal (magic 0) |
  | `includeForeign` | `InpManageForeignPositions` (false) | also act on ANOTHER EA's positions |

  Both false -- the default -- makes `IsCommandableMagic` identical to `IsOurMagic`, so an untouched
  install behaves exactly as it did before this group existed: only positions this EA opened are
  ever closed, scaled, reversed or re-stopped. **That equivalence is the safety property the whole
  feature rests on.**

  This is what decides whether `CLOSE_ALL`, `NUKE_ALL`, `SCALE_OUT`, `REVERSE_ALL`,
  `CLOSE_POSITION`, `CANCEL_PENDINGS`, `PANIC_BREAKEVEN`, `MODIFY_SL_TP`'s ticket and account-wide
  scopes, `GlobalBreakevenManager`, the Basket Target, the Basket Equity Trail, the Time Exit rule
  and Symbol Breakeven Auto-Close act on trades placed by hand in MT5. At the default they all skip
  such a trade silently -- which is why they read as doing nothing on a hand-traded account rather
  than as being scoped.

  It also widens `ComputeBasketFloatingProfit`, the sum those money-threshold features arm on: a
  feature has to measure the same set it acts on, or the trader's own trades could never arm the
  sweep that manages them. `BASKET_STATUS.totalFloatingPnl` stays `IsOurMagic`-narrow regardless
  (`ComputeOwnedFloatingProfit`), because `vps_bridge/src/risk/drawdownGuard.ts` gates new orders
  off it -- widening what that guard polices is a risk-policy decision of its own, not a side effect
  of widening control. The widened figure rides alongside as `basketScopeFloatingPnl`.

  `includeForeign` is a **separate switch, not a bigger version of the same one**: the other EA
  keeps managing those tickets, so both systems write stops to one position and the last writer
  wins. The EA refuses it unless `includeManual` is on as well (both at OnInit and on every write,
  returning that in `EA_CONFIG`'s `notes`), so the widest scope can never be reached by flipping one
  switch, and the app puts a typed confirmation in front of it.

  **Out of scope whatever this is set to**, each for its own reason:
  - the **equity kill-switch's position sweep** -- it fires autonomously on a drawdown trip, and
    flattening hand-placed trades without anyone asking needs its own deliberate decision. That
    decision is its own input, `InpKillSwitchIncludesManual` (default `false`): off, the trip
    sweeps only `IsOurMagic` positions exactly as it always has; on, it flattens (or freezes, per
    `InpKillSwitchPreferHedge`) **every** position on the account and cancels **every** resting
    order, with no magic filter. Live Rescue tickets stay excluded either way — a second,
    uncoordinated hedge against a host Rescue is already covering would breach Rescue's own G1
    anti-reversal ceiling, which is not a scope question. It is an input rather than a
    `SET_EA_CONFIG` field on purpose: widening what an autonomous guard flattens should require
    touching the EA, not an app toggle.

    Note the asymmetry this leaves in place: the trip's **pending-order** cancel goes through
    `CancelAllPendingOrders`, which *does* follow the Basket Command Scope. With `includeManual`
    on, a drawdown trip therefore cancels hand-placed resting orders while leaving hand-opened
    positions running. `InpKillSwitchIncludesManual` closes that gap when enabled (both halves
    sweep everything); with it off, both halves keep their historical behaviour;
  - the **Chandelier trail** and the **Grid Breakeven Lock** -- continuous writers keyed by our own
    magic bands, which under this scope would re-stop a hand-placed trade every few seconds forever;
  - `MODIFY_SL_TP`'s **`orderId` scope** -- a hand-opened position has no `orderId` to match.

  Applies **live**, and narrowing is as safe as widening: a stop this EA already wrote to a
  hand-opened position stays exactly where it is, back under the trader's own management.
  `BASKET_STATUS` reports the active scope as `basketScope` (`"EA"` / `"EA_MANUAL"` / `"ALL"`) so
  the app can name the trades a command will hit instead of promising "every position".
- **Global Basket Breakeven threshold** (`globalBreakeven.thresholdMoney` on `SET_EA_CONFIG`,
  `InpGlobalBEThresholdMoney`, clamped to `[0.01, 1000000]`) -- the total in-scope basket floating
  profit at which `GlobalBreakevenManager` locks every winning position to its own fee-inclusive
  breakeven. The on/off switch stays on `SET_GLOBAL_BREAKEVEN`; only the threshold lives here.

  Before it was settable there was no way to see or change the number the feature was waiting for,
  so an enabled lock that never fired was indistinguishable from a broken one. `BASKET_STATUS`
  carries it as `breakevenThresholdMoney` for the same reason. A write re-arms the lock, since the
  latch was decided against the old number. Must be `> 0`: a threshold of 0 would arm the sweep
  permanently, including on a basket sitting at a loss.
- **Trail Past Breakeven** (`globalBreakevenTrail` on `SET_EA_CONFIG`, `GlobalBreakevenManager`'s
  trail -- see **Global Basket Breakeven Trail** under [Trading model](#trading-model) for the
  mechanics) -- the app's Settings -> EA Tuning card for the trail.

  | field | input | default | clamped to |
  |---|---|---|---|
  | `enabled` | `InpGlobalBETrailEnabledDefault` | `false` | -- |
  | `stepPips` | `InpGlobalBETrailStepPips` | `5` | `[0.1, 1000]` |
  | `distancePips` | `InpGlobalBETrailDistancePips` | `0` | `[0, 10000]` |
  | `coverage` | `InpGlobalBETrailCoverage` | `"ALL"` | `"ALL"` / `"HALF"` |

  Unlike `globalBreakeven`, the switch lives here too: the Dashboard's quick toggle
  (`SET_GLOBAL_BREAKEVEN_TRAIL`) writes the same state through the same `GlobalBETrailApply`, and
  both paths persist and answer with `EA_CONFIG`, so neither can leave a stale value in the
  snapshot for a restart to bring back. All four apply live from the next sweep and can only ever
  tighten the stop of a leg the breakeven lock already reached -- nothing here opens, closes or
  loosens anything -- and none of them does anything while Global Basket Breakeven itself is off
  (that switch stays on `SET_GLOBAL_BREAKEVEN`, session-only). An unknown `coverage` is refused
  with a note and the rest of the group still applies.

  Two consequences of persisting the trail but not the base lock's switch: after a restart a
  restored "trail on" waits, inert, until Global Basket Breakeven is switched on again (or
  `InpGlobalBEEnabledDefault` is `true`); and a Dashboard trail toggle that differs from the
  Inputs is an override like any other, so it counts towards the "restored N override(s)"
  warning and chart banner on the next start.
- **Grid Breakeven Lock** (`gridBreakeven` on `SET_EA_CONFIG`, `GridBreakevenUpdate` in
  `StrategyXGrid.mqh`) -- moves a **grid leg's** stop to **that leg's own** fee-inclusive breakeven
  (`ComputeFeeInclusiveBreakeven`: entry + spread + commission + swap + `InpFIBL_BufferPips`) once
  the leg itself is far enough into profit.

  | field | input | meaning |
  |---|---|---|
  | `enabled` | `InpGridBEEnabled` (false) | master switch |
  | `triggerPoints` | `InpGridBETriggerPoints` (0) | per-leg profit in POINTS that moves that leg; 0 = off |
  | `triggerMoney` | `InpGridBETriggerMoney` (0) | the same in account currency (P&L + swap + commission); 0 = off |

  Measured **per leg**, not per grid: grid legs fill at different prices, so each one qualifies at
  its own moment and moves independently. Whichever trigger is met first fires. Enabled with both at
  0 arms nothing -- the EA logs that at init and returns it in `EA_CONFIG`'s `notes` on a write,
  rather than presenting a switch that reads as armed and moves nothing.

  Scoped to `IsGridMagic` legs deliberately. The pre-existing account-wide `GlobalBreakevenManager`
  (`SET_GLOBAL_BREAKEVEN`) arms off **total basket** floating profit and then sweeps every magic band
  with no per-strategy branch at all, so a grid leg could be moved to breakeven by profit earned
  somewhere else entirely on the account. While `enabled` is true, `LockAllWinningLegsToBreakeven`
  skips grid legs, leaving exactly one automatic breakeven writer on them; with it false -- the
  default -- that sweep is unchanged.

  Two guards before any write, in order: the breakeven must not sit on the **wrong side of market**
  (it would be rejected outright rather than "closing at a small loss" -- the same test the
  account-wide sweep applies), and the write must **improve** the existing stop. That second guard
  is the ratchet: a grid leg can already carry a tighter stop than its own breakeven, because the
  Chandelier trail ratchets one toward price every `InpChandelierCheckSec` on any deploy it is armed
  for, and writing breakeven unconditionally there would *widen* a stop already protecting more
  money. Runs from the shared `OnTimer` cadence block immediately after `RunnerIsolationUpdate`, so
  it sees the trail's stop for that same tick. Rescue-adopted tickets are skipped, same exclusion
  every other sweep applies.

  All three apply **live** under the governing invariant above: none opens or closes anything, they
  only decide whether a future sweep moves a stop.
- **Magic-number bands** (canonical table in `MagicBands.mqh`), all relative to `InpMagicBase`,
  each bounded above by the next so shared sweeps can never misclassify one scheme's magics as
  another's:
  `[0, InpGridMagicOffset)` tranche groups ·
  `[InpGridMagicOffset, 600000)` grid legs ·
  `[600000, InpZVwapMagicOffset)` reserved (retired Martingale/DCA ladders) ·
  `[InpZVwapMagicOffset, 1100000)` VWAP Fade ·
  `[1100000, 1200000)` Night Scalp (`MTX_NIGHT_SCALP_MAGIC_OFFSET`) ·
  `[1200000, 1300000)` Swing (`MTX_SWING_MAGIC_OFFSET`) ·
  `[1300000, InpProfitCycleMagicOffset)` reserved (retired Envelopes and Trend) ·
  `[InpProfitCycleMagicOffset, 1600000)` Profit Cycle scalp legs · `[1600000, InpRescueMagicOffset)` Zones (`TradeZones.mqh`) ·
  `[InpRescueMagicOffset, InpKillSwitchHedgeMagicOffset)` Rescue Hedge legs ·
  `InpKillSwitchHedgeMagicOffset` exactly (one magic, and `IsOurMagic`'s upper bound) the equity
  kill-switch's emergency freeze hedges (`MagicForKillSwitchHedge`, `CheckEquityKillSwitch`).
  The two reserved bands belonged to strategies the app never had a way to deploy, which were
  removed in EA 3.00. Night Scalp and Swing (EA 4.00) were carved out of the top of the old VWAP
  band rather than out of a reserved gap, which might still hold a live leftover leg. Their offsets live on as constants (`MTX_RETIRED_*_MAGIC_OFFSET`) because
  `IsGridMagic` and `IsZVwapMagic` are bounded by them, and a leg a retired strategy left open still
  reads as EA-owned (`IsRetiredStrategyMagic` keeps the decoders from misreading it as a tranche
  group) -- it keeps its broker-side SL/TP and is still covered by CLOSE_ALL/NUKE_ALL and the
  kill-switch. **A new band goes into a reserved gap or BETWEEN two existing ones, never on top**:
  nothing above the kill-switch hedge magic is this EA's (`IsOurMagic` is bounded there), so a band
  appended above it would be invisible to every ownership test. `OnTradeTransaction`'s
  dispatch tests the narrower Profit Cycle band before Rescue's for the same reason.
- **Profit Cycle** (`ProfitCycle.mqh`, `START_PROFIT_CYCLE` / `STOP_PROFIT_CYCLE` /
  `PROFIT_CYCLE_STATUS` / `PROFIT_CYCLE_REJECTED`): runs a mean-reversion scalp ladder alongside a
  losing position and spends most of each banked scalp partially closing it. The third option beside
  Rescue Hedge (freeze the loss) and `REDUCE_POSITION` (take it) — this is the one that makes the
  loss *smaller*.

  **The arithmetic**, stated here because it is non-obvious and someone will otherwise "fix" it in
  the wrong direction:

  ```
  V_shave = V_losing * (cashForShave / floatingLossCash)
  ```

  Closing `V_shave` **realizes** that fraction of the floating loss. 1.00 lot floating -$100, a +$10
  scalp at 80%: 0.08 lots close, realizing -$8, leaving 0.92 lots floating -$92. Account +$2, loser
  8% smaller. The slice of loss is paid for by the scalp rather than by equity, and the withheld 20%
  accumulates as a real gain. `floatingLossCash` **must** include swap and commission or every shave
  under-closes, and it is re-read live per shave, never cached.

  **The credit buffer holds POST-ratio cash.** The reserve is withheld once, as the cash arrives.
  Buffering pre-ratio money and re-multiplying next round takes it twice off the same cash ($8
  buffered plus a $10 scalp gives `(10+8)*0.8 = 14.40`, where the honest figure is `8 + 10*0.8 =
  16.00`). The rounding remainder is carried rather than discarded, or a little leaks on every shave.
  `NormalizeVolume`'s `MathFloor`-to-step is what keeps the partial close from being rejected, and a
  sub-minimum shave **buffers rather than rounding up** — closing the broker minimum anyway would
  realize more loss than the scalp funded. A final-close rule handles the last remainder, since a
  position never reaches 0.00 lots: it closes and vanishes.

  **It is not free money, and `scalpPnlCumulative` counts LOSING scalps.** Shaving is a *transfer*
  from floating loss to realized loss, funded by the scalps. If they do not earn, the trader has paid
  spread to convert paper loss into booked loss. `PROFIT_CYCLE_STATUS` carries `netCashEffect` as its
  own field so no UI can show shaved volume without it — a cycle whose scalps lose still accumulates
  shaved volume from its wins. `InpProfitCycleMaxScalpLoss` (default `50.0`, `0` disables) stops the
  cycle when cumulative scalp P&L goes far enough negative.

  **Guards**: `ADX(M5,14)` above `InpProfitCycleAdxMax` refuses **new** entries only — an open scalp
  keeps its stop and runs to completion, since closing it on a regime flip would breach the governing
  invariant this file inherits from `RescueHedge.mqh` (*a live tuning change may only ever REFUSE a
  future action, never CLOSE or OPEN a position*). Every scalp carries a stop, no exception. Hedging
  accounts only. Mutually exclusive with Rescue Hedge in **both** directions: a shave shrinks the
  host, which G7 (`RescueTrimHedgeToCeiling`) would read as a hand partial-close and answer by
  trimming the hedge — a response to something nobody did.

  `MarketRegimeAnalyzer` is deliberately **not** reused: it is one instance bound to the attached
  chart symbol on `PERIOD_CURRENT`, while a cycle targets whatever symbol the loser is on. Per-symbol
  M5 ADX/ATR handles are cached and released when the last cycle on that symbol ends.

  Partial closes go through `ReducePositionByVolume` (`BasketManager.mqh`), split out of
  `ReducePositionByTicket` so both reach the same submit path — including its documented refusal to
  re-check ownership, which is what lets either work on an adopted position at all. No `CTrade`:
  this codebase submits everything through `OrderSendAsync`, and `CTrade` is synchronous.
- **Account margin mode**: `IsHedgingAccount()` tests `== ACCOUNT_MARGIN_MODE_RETAIL_HEDGING` rather
  than `!= RETAIL_NETTING`, because three modes exist and `EXCHANGE` also cannot hold independent
  opposite positions -- the old netting-only startup warning was silent on it. Reported to the app as
  `ACCOUNT_INFO`'s `marginMode`/`hedgingSupported` so the Rescue control can be gated before it is
  ever offered; the EA re-checks server-side regardless and answers `RESCUE_REJECTED`.
