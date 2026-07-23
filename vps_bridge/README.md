# vps_bridge

Secure relay between the Android client and the MT5 EA.

```
Android client  <--WSS/TLS + HMAC-SHA256-->  vps_bridge  <--TCP (loopback, newline-JSON)-->  MT5 EA
```

## Setup

### Windows (production -- same machine as MetaTrader 5)

```powershell
.\scripts\setup-windows.ps1
```

Checks for Node.js (offers to install via winget if missing), runs `npm install`, creates `.env`
with a freshly generated `HMAC_SECRET` (only if you haven't customized it already), generates a
self-signed dev TLS certificate if `openssl` can be found, and builds. Pass
`-RegisterStartupTask` to also register a Scheduled Task that starts the bridge at logon. See
`scripts/setup-windows.ps1 -?` for details, and the root [README.md](../README.md) for how this
fits into the full setup (EA + bridge + app).

### Manual / other platforms

```bash
npm install
cp .env.example .env   # fill in HMAC_SECRET and TLS paths
```

For local development, generate a self-signed cert:

```bash
openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout certs/server.key -out certs/server.crt \
  -days 365 -subj "/CN=localhost"
```

## Scripts

- `npm run dev` — run with ts-node-dev (auto-restart on change)
- `npm run build` — compile TypeScript to `dist/`
- `npm start` — run the compiled build
- `npm run typecheck` — type-check without emitting

## Protocol

### WSS envelope (Android -> bridge)

Every message is a signed envelope:

```json
{
  "type": "EXECUTE_ORDER",
  "timestamp": 1732000000000,
  "nonce": "a1b2c3d4e5f6",
  "signature": "<hex hmac-sha256>",
  "payload": { "...": "..." }
}
```

- `timestamp` is epoch milliseconds and must be within `HMAC_MAX_SKEW_MS` (default 3000ms) of the
  server clock, in either direction. Older (or future-dated) payloads are discarded.
- `nonce` must be unique per signed message; replays within the freshness window are rejected.
- `signature` is `HMAC-SHA256(secret, "${type}.${timestamp}.${nonce}.${canonicalPayload}")`, hex
  encoded. `canonicalPayload` is `JSON.stringify(payload)` with object keys sorted recursively
  (see `src/security/canonicalJson.ts`) — clients must serialize the payload with the same key
  ordering before signing.

The bridge replies with `{"type":"ACK","ackType":"...","timestamp":...}` on success or
`{"type":"ERROR","code":"...","detail":"...","timestamp":...}` on rejection (`INVALID_JSON`,
`INVALID_ENVELOPE`, `REPLAY_DETECTED`, `SIGNATURE_INVALID`, `INVALID_PAYLOAD`,
`GRID_RISK_EXCEEDED`).

The server pings each client every `HEARTBEAT_INTERVAL_MS` (default 3000ms) and terminates any
connection that misses a pong.

### Message payloads

Defined as JSON Schema (draft-07) in `src/schemas/`, validated with Ajv:

- `ACCOUNT_INFO` — broker/account snapshot (`accountInfo.schema.ts`). The EA only sends this once
  per TCP connection (on connect, and again on its own reconnects) -- not periodically. The bridge
  caches the latest one and replays it immediately to every newly-connected Android client, so a
  client that connects *after* the EA's one-shot broadcast (e.g. reinstalling the app, or
  reconnecting after the EA has already been up for a while) still gets the current snapshot
  instead of waiting indefinitely for the EA to happen to reconnect.
- `EXECUTE_ORDER` — order request; `stopLoss` is a required field, rejected by the bridge before
  it ever reaches the EA (`executeOrder.schema.ts`)
- `TRADE_UPDATE` — fill/close/modify events relayed from the EA back to Android
  (`tradeUpdate.schema.ts`). Not cached/replayed -- it's a one-off event log, so replaying an old
  one on connect would misleadingly look like a brand new fill/close.
- `DEPLOY_STRATEGY_X` — deploys a price-range grid (`deployStrategyX.schema.ts`): `direction`
  (`BUY` or `SELL` -- applies to every grid level uniformly, never mixed), `rangeStart`,
  `rangeEnd`, `gridLevels`, `outerSL` (required, same "no SL, no order" rule as `EXECUTE_ORDER`,
  and must clear the entire range on the side implied by `direction` -- every level shares this
  one stop, and a stop can only ever be valid on one side of an entry), and `totalRiskPercent`.
  Before being forwarded to the EA, `totalRiskPercent` is checked against `MAX_GRID_RISK_PERCENT`
  by `src/risk/gridRiskGuard.ts` — both as a flat percent cap and, once an `ACCOUNT_INFO` balance
  has been seen, as the resulting cash-at-risk — and rejected with `GRID_RISK_EXCEEDED` if it
  exceeds either.
- Basket & Execution Control Tools (all magic-number scoped on the EA side, see
  `mt5_ea/README.md`'s Protocol section for exactly what each one does):
  - `CANCEL_PENDINGS`, `CLOSE_ALL`, `NUKE_ALL` — no fields (`cancelPendings.schema.ts`,
    `closeAll.schema.ts`, `nukeAll.schema.ts`).
  - `SET_BASKET_TARGET` / `SET_BASKET_EQUITY_TRAIL` — `enabled` (required) plus `targetMoney` /
    `trailMoney` respectively (optional at the schema level — the EA itself rejects enabling either
    without a positive value).
  - `SCALE_OUT` — `percent`, `(0, 100]`.
  - `SET_TIME_EXIT_RULE` — `enabled` (required) plus `maxMinutesOpen` (optional at the schema level,
    same EA-side rejection rule as the two above).

### TCP bridge (bridge <-> MT5 EA)

The bridge listens on `127.0.0.1:5555` (loopback only, no TLS/HMAC — trust boundary is the local
host) and accepts a connection from the EA. Messages are newline-delimited JSON objects of the
shape `{"type": "...", "payload": {...}}`. `EXECUTE_ORDER` messages received over WSS are forwarded
here; anything the EA sends is broadcast back out to connected Android clients as `TRADE_UPDATE`.

If the listener fails to bind it retries with exponential backoff (1s up to 15s). If the EA
disconnects, the bridge simply accepts its next reconnection.
