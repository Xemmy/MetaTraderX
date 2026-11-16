# Architecture and data flow

## Contents
- Topology
- App → bridge (WSS envelope)
- Bridge processing pipeline
- Routing: accountId, broadcast, copy trading
- Bridge → EA (TCP)
- EA → app (broadcasts, caching, replay)
- Messages the bridge answers itself
- Supervisor and Control Panel side channel

## Topology

```
Phone (Flutter)                 VPS (Windows, same host)
┌──────────────┐  WSS :8443   ┌─────────────────────┐  TCP 127.0.0.1:5555  ┌──────────────┐
│ android_app  │─────────────▶│ vps_bridge (Node)   │◀─────────────────────│ BridgeEA #1  │ MT5 terminal (account A)
│ HMAC signer  │◀─────────────│ wsServer ⇄ relay ⇄  │◀─────────────────────│ BridgeEA #2  │ MT5 terminal (account B)
└──────────────┘  JWT on      │ tcpBridge           │   EA is the TCP      └──────────────┘
                  handshake   └─────────────────────┘   *client*; one terminal = one account
```

- MT5 and the bridge must run on the **same machine**. The TCP hop has no TLS or HMAC, and its trust boundary is localhost plus `TCP_ALLOWED_IPS`.
- One MT5 terminal holds exactly one logged-in account, so multi-account means multiple terminals, each running its own BridgeEA instance. Each one connects to the bridge and identifies itself with an `INIT` handshake carrying its `account_id`.

## App → bridge (WSS envelope)

```json
{ "type": "EXECUTE_ORDER", "timestamp": 1732000000000, "nonce": "…", "signature": "<hex>",
  "accountId": "…optional…", "broadcast": false, "payload": { … } }
```

- `signature = HMAC-SHA256(HMAC_SECRET, "${type}.${timestamp}.${nonce}.${accountId}.${broadcast}.${canonicalPayload}")`. An absent `accountId` is rendered as `""`, and `broadcast` as `1`/`0`. `canonicalPayload` is JSON with keys sorted recursively (`vps_bridge/src/security/canonicalJson.ts`, mirrored by `android_app/lib/core/security/canonical_json.dart`).
- The timestamp must be within `HMAC_MAX_SKEW_MS` of the server clock. The code default is 3000 (`config.ts`), while `.env.example` ships 15000. The nonce must be unused, and the cache keeps entries for 2 × skew.
- The connection itself must have passed the JWT check (`Authorization: Bearer`) during the WebSocket upgrade.

## Bridge processing pipeline (`src/ws/wsServer.ts`)

1. JSON parse → envelope shape (`envelope.schema.ts`) → nonce → signature.
2. Payload schema (Ajv, `additionalProperties: false`, `src/schemas/validator.ts`).
3. Account scope check for scoped JWTs (`ACCOUNT_NOT_AUTHORIZED`).
4. Self-answered types are replied to directly (see below) and never reach the EA.
5. Pre-trade guards for order-placing commands (`evaluatePreTradeGuards`): drawdown, daily loss, grid risk, free margin, market regime, slippage, Z-VWAP consecutive losses. A broadcast runs them per terminal.
6. `relay.ts` delivers commands in `forwardedToEa` to the target terminal(s) through `tcpBridge.ts`, mapping `symbol` to each broker's spelling at delivery time (`utils/symbolMapper.ts`).
7. The reply is `ACK` (`{type:"ACK", ackType, orderId, accountId, timestamp}`), sent only **after** delivery was attempted. A command that reached no terminal gets `ERROR` `TERMINAL_NOT_CONNECTED`. On failure the reply is `ERROR` `{code, detail, orderId, accountId}`, and every code carries a human-readable `detail`.

Error codes: `INVALID_JSON`, `INVALID_ENVELOPE`, `REPLAY_DETECTED`, `SIGNATURE_INVALID`, `INVALID_PAYLOAD`, `ACCOUNT_NOT_AUTHORIZED`, `DRAWDOWN_LIMIT_EXCEEDED`, `DAILY_LOSS_LIMIT_EXCEEDED`, `MARKET_REGIME_TRENDING`, `GRID_RISK_EXCEEDED`, `MARGIN_REQUIREMENT_EXCEEDED`, `ZVWAP_CONSECUTIVE_LOSS_LIMIT`, `SLIPPAGE_EXCEEDED`, `TERMINAL_NOT_CONNECTED`, `ASSISTANT_UNAVAILABLE`, `ASSISTANT_PROVIDER_ERROR`, plus terminal-management codes (`TERMINAL_MANAGEMENT_NOT_AUTHORIZED`, `ACCOUNT_ALREADY_MANAGED`).

## Routing: accountId, broadcast, copy trading

- With `accountId` set, the command goes to that one terminal.
- With neither `accountId` nor `broadcast` set, the command goes to the lone connected terminal. If 2 or more are connected it is dropped.
- `broadcast: true` (the legacy Trade Copier) fans out to every terminal that passes its own guards. `volume` is a literal lot size on every EA.
- **The app's copy trading sends one signed envelope per target account** with per-account sizing: scale by equity, lot × multiplier, or a fixed lot. Each leg gets its own ACK/ERROR. A cross-broker leg can set `EXECUTE_ORDER.reanchorStops` + `price` so the EA keeps the SL/TP *distance*.
- Commands that address a ticket, a deployId or a symbol (MODIFY_SL_TP, RESCUE_HEDGE, MODIFY_GRID, SET_EA_CONFIG, RESET_SAFETY_LOCKOUT, …) are single-`accountId` only and never broadcast.

## Bridge → EA (TCP, `src/tcp/tcpBridge.ts`)

- The format is newline-delimited `{"type": "...", "payload": {...}}`. The bridge is the server, and the EA connects out to `InpBridgeHost:InpBridgePort` (default `127.0.0.1:5555`).
- The bridge sends `PING` every `HEARTBEAT_INTERVAL_MS` (3 s), and a terminal that doesn't `PONG` gets its socket destroyed. The EA's watchdog cancels its own pending orders after 15 s of silence (`InpWatchdogDisconnectSec`), or after 120 s while reconnecting.
- The EA's `INIT` is unauthenticated today (open item in `next.md` §8).

## EA → app (broadcasts, caching, replay)

The EA emits `ACCOUNT_INFO` (once per connection), `TICK`, `TRADE_UPDATE`, `BASKET_STATUS` (periodic), `MARKET_REGIME`, `MTF_STRUCTURE`, `AUTO_STRATEGY_STATUS`, `STRATEGY_DEPLOYS_STATUS`, `MARKET_WATCH_SYMBOLS`, `EA_CONFIG`, `EMERGENCY_HALT`, `SAFETY_LOCKOUT_CLEARED`, `RESCUE_STATUS`/`RESCUE_REJECTED`, `PROFIT_CYCLE_STATUS`/`…_REJECTED`, `MAX_LOT_LADDER_STATUS`, `STRUCTURE_ANALYSIS_ERROR` and `PONG`. The bridge tags them with `accountId` and relays them to apps that are allowed to see that account. The bridge also derives its own `SYMBOL_EXPOSURE` frame from cached positions (`analysis/symbolExposure.ts`).

The bridge **caches and replays** to newly connecting apps per account: ACCOUNT_INFO, BASKET_STATUS, EMERGENCY_HALT, AUTO_STRATEGY_STATUS, STRATEGY_DEPLOYS_STATUS, MARKET_REGIME, MTF_STRUCTURE (periodic only, never `onDemand`), EA_CONFIG and MARKET_WATCH_SYMBOLS. TRADE_UPDATE is never replayed. On terminal disconnect, everything except EMERGENCY_HALT is dropped, so the lockout banner survives a flapping link.

## Messages the bridge answers itself (never reach MT5)

| App sends | Bridge replies | Source |
|---|---|---|
| `GET_REGIME_SNAPSHOT` | `REGIME_SNAPSHOT` (Grid vs Pullback recommendation + risk budget) | `analysis/strategyRecommender.ts` |
| `GET_STRUCTURE_SNAPSHOT` | `STRUCTURE_SNAPSHOT` | `analysis/structureSnapshot.ts` |
| `GET_AVAILABLE_SYMBOLS` | `AVAILABLE_SYMBOLS` | `utils/symbolMapper.ts` |
| `Q_ASSISTANT` | `ASSISTANT_RESPONSE` (LLM call server-side) | `assistant/` |
| `GET_NEWS` | `NEWS_FEED` (or `NEWS_UNAVAILABLE`) | `news/` (Finnhub calendar, GDELT) |
| `GET_TRADE_HISTORY` | `TRADE_HISTORY` from the JSONL journal | `persistence/tradeJournal.ts` |
| `SET_TRADING_PLAN` | `TRADING_PLAN_STATE` (also pushed on change and replayed on connect) | `plan/tradingPlanStore.ts` |
| `GET_EQUITY_HISTORY` | `EQUITY_HISTORY`: chart points, day rows and a drawdown summary from the recorded balance/equity samples | `persistence/equityJournal.ts` |
| `ADD_ACCOUNT` / `RESTART_TERMINAL` / `LIST_MANAGED_TERMINALS` | ACK + `TERMINAL_STATUS` / `MANAGED_TERMINALS` | `terminals/terminalProvisioner.ts` |

These replies come *instead of* an ACK, because the app renders every ACK as order feedback. `REQUEST_STRUCTURE_ANALYSIS` is the one analysis type that **is** forwarded, because it needs other timeframes that only the EA can read.

## Supervisor and Control Panel side channel

`npm run supervise` runs `src/supervisor.ts`, which spawns `dist/index.js`, restarts it 3 s after a crash (at most 5 times in 10 minutes), and polls a control file in MT5's `Common\Files`. The EA's on-chart `ControlPanel.mqh` writes `{"command":"RESTART"|"STOP"|"START", requestId, requestedAt}` there and reads back a status file. Plain `npm start` ignores the panel.
