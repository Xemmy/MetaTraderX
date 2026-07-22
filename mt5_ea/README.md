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
installed) and copies `BridgeEA.mq5` into its `MQL5/Experts/` folder. Pass `-MetaEditorPath` to
also have it compile the EA for you via MetaEditor's command line; otherwise open MetaEditor and
press F7 yourself. It prints the remaining GUI-only steps (Algo Trading, allow-list, attach to
chart, hedging mode) at the end -- see `scripts/install-ea.ps1 -?` for all parameters.

### Manual steps (or what the script above automates)

1. Copy `BridgeEA.mq5` into `MQL5/Experts/` in your terminal's data folder and compile it in
   MetaEditor.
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

## Protocol

Same loopback contract as `vps_bridge/README.md` describes for the TCP hop: newline-delimited
JSON, `{"type": "...", "payload": {...}}`, no TLS/HMAC (trust boundary is the local host).

### Outbound (EA -> bridge)

- `ACCOUNT_INFO` — sent once on connect (and again after every reconnect). Matches
  `vps_bridge/src/schemas/accountInfo.schema.ts` (`broker`, `accountId`, `balance`, `equity`,
  `currency`, `leverage`, `server`), plus an additional `symbol` object with the chart symbol's
  specs (`SymbolInfoDouble`: point, tick value/size, volume min/max/step, contract size) and
  current spread. The bridge doesn't schema-validate this direction, so the extra field is safe.
- `TICK` — pushed from `OnTick()` whenever bid/ask actually changes: `symbol`, `bid`, `ask`,
  `spreadPoints`, `timestamp`. Not one of the three bridge-defined message types; the relay
  forwards whatever `type` the EA sends, so this rides the same channel without needing a
  bridge-side schema change.
- `TRADE_UPDATE` — one per fill, partial close, full close, rejection, matching
  `tradeUpdate.schema.ts` (`orderId`, `ticket`, `status`, `price`, `volume`, `timestamp`).

### Inbound (bridge -> EA)

- `EXECUTE_ORDER` — matches `executeOrder.schema.ts`. **`volume` is interpreted as Risk % of
  account balance (0-100), not a raw lot size** — this is what lets the EA's dynamic lot-size
  calculation (risk % x `SYMBOL_TRADE_TICK_VALUE` vs. stop distance) mean anything; it also
  matches the schema's `maximum: 100` bound far better than a literal lot cap would. Set
  `InpVolumeIsRiskPercent = false` on the EA if you'd rather send literal lots instead.
  `stopLoss` is required — the EA independently rejects any order missing it, on top of the
  bridge already enforcing that at the schema level (CLAUDE.md safety rule).

## Trading model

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
  so it still applies to runners on symbols other than the chart's own).
- **Position-size cap**: `InpMaxLotCap` is enforced locally regardless of the risk-derived size
  (CLAUDE.md hard limit).
