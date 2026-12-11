# vps_bridge (Node.js ≥ 20, TypeScript)

## Contents
- Module map
- Risk guards
- Configuration (.env)
- Scripts and running
- Tests
- Gotchas

Long-form doc: `vps_bridge/README.md`, which covers the protocol, every payload and every feature.

## Module map (`vps_bridge/src/`)

| Path | Role |
|---|---|
| `index.ts` | Entry point. Logs `BRIDGE_VERSION`, starts WSS + TCP and wires the relay. |
| `config.ts` | Reads every env var once at import time (`envNumber` rejects non-finite values). `BRIDGE_VERSION` must equal `package.json` `version`. |
| `supervisor.ts` | Optional parent process (`npm run supervise`): restarts on crash, plus the control-file protocol for the EA Control Panel. |
| `logger.ts` | pino logger, with `logs/bridge.log` rolled at 20 MB. |
| `ws/wsServer.ts` | WSS server. JWT check in `verifyClient`, envelope/HMAC/nonce/schema validation, guard pipeline, per-account telemetry caches + replay, self-answered reads, ACK/ERROR. The largest file. |
| `relay.ts` | `forwardedToEa` (the list of types delivered to MT5), routing by `accountId`/broadcast/lone terminal, and symbol mapping at delivery. |
| `tcp/tcpBridge.ts` | TCP server for EAs: INIT handshake, IP allowlist, PING/PONG heartbeat, newline framing. |
| `schemas/*.schema.ts` | One Ajv JSON Schema per app→bridge command (draft-07, `additionalProperties: false`). |
| `schemas/validator.ts` | Maps `type` to its compiled validator (`payloadValidators`). |
| `schemas/types.ts` | `MESSAGE_TYPES` (every app→bridge type) + TS payload interfaces, including EA-originated frames. |
| `security/` | `hmac.ts` (sign/verify), `canonicalJson.ts`, `nonceCache.ts`, `jwt.ts` (`issueAccessToken`/`verifyAccessToken`, HS256), `ipAllowlist.ts`. |
| `risk/` | Pre-trade guards (below) and `overridableGuards.ts` (the "Trade Anyway" whitelist). |
| `analysis/` | `strategyRecommender.ts` (REGIME_SNAPSHOT + risk budget), `structureSnapshot.ts` (STRUCTURE_SNAPSHOT), `symbolExposure.ts` (per-symbol money-at-risk). |
| `utils/symbolMapper.ts` | Broker symbol catalog per account, `normalizeSymbolId` (XAUUSDm→XAUUSD, GOLD→XAUUSD), conservative resolution. |
| `terminals/terminalProvisioner.ts` | ADD_ACCOUNT / RESTART_TERMINAL / LIST_MANAGED_TERMINALS: clones a portable MT5 template, writes a `/config:` ini and launches `terminal64.exe /portable`. |
| `terminals/serverListDiscovery.ts` | Finds, read-only, a `config\servers.dat` on the VPS that knows a new account's server (other accounts' terminals, installed MT5s, `TERMINAL_SERVER_SOURCES`), so the broker needn't be added to the template. |
| `terminals/programFileSync.ts`, `terminals/peVersion.ts` | Before a managed terminal starts, copies the newest MT5 build on the VPS (compared by `terminal64.exe`'s PE FileVersion) into the template and that terminal, top-level `.exe`/`.dll` only, staged and swapped all-or-nothing, so LiveUpdate doesn't install (and ask admin rights for, under UAC) a build the VPS already has. |
| `terminals/terminalLogDiagnosis.ts` | Reads a failed terminal's log to explain the failure to the trader. |
| `assistant/` | `Q_ASSISTANT` → LLM (`anthropicProvider.ts`, `openAiCompatibleProvider.ts`, via `fetch`, no SDK). `promptBuilder.ts` keeps it from trading; with `allowProposals` it may only record settings proposals (`proposals.ts`, data returned to the app). `agentLoop.ts` runs the model's read-only lookups (`tools.ts`: positions, pending orders, regime, structure, trade-history summary, news) with optional app-sent `history` for memory. |
| `news/` | `GET_NEWS` → `NEWS_FEED`: `finnhubCalendarProvider.ts`, `gdeltProvider.ts`, cache + poller. Never reaches MT5. |
| `notifications/criticalEventNotifier.ts` | Telegram/Discord page on EMERGENCY_HALT and terminal disconnect, deduped. |
| `persistence/tradeJournal.ts` | Append-only `<TRADE_JOURNAL_DIR>/<accountId>.jsonl` of TRADE_UPDATEs, which backs `GET_TRADE_HISTORY`. |
| `persistence/equityJournal.ts` | One balance/equity sample per account per interval, taken from `ACCOUNT_INFO`, in monthly files under `EQUITY_HISTORY_DIR`. Async writes. Backs `GET_EQUITY_HISTORY`. Covers hand-opened trades too; does not know deposits from gains (`flowsKnown: false`). Attached in `index.ts`, so a test server without it writes nothing. |
| `plan/tradingPlanStore.ts`, `plan/tradingPlanGuard.ts` | The trader's own per-account rules (`SET_TRADING_PLAN` → `TRADING_PLAN_STATE`): daily and weekly loss limit on equity (latched), entries per day, pause after losing orders, trading hours, risk per order, lock in a good day. Refuse-only, checked at the top of `evaluatePreTradeGuards` for entry types, never for exits. Commitment defers any loosening to the next day boundary. Persisted to `TRADING_PLAN_PATH`. Attached in `index.ts`. |
| `signals/` | Telegram signal text parser. Step 1 of `docs/TELEGRAM_SIGNALS_PLAN.md` and **not wired yet** on purpose. |

## Risk guards (`src/risk/`)

| Guard | Code | Applies to | Config |
|---|---|---|---|
| `drawdownGuard.ts` `checkDrawdown` | `DRAWDOWN_LIMIT_EXCEEDED` | order-placing types | `MAX_DRAWDOWN_PERCENT` (default 80; ≤0 disables) |
| `gridRiskGuard.ts` `checkGridRisk` | `GRID_RISK_EXCEEDED` | grid deploy % and cash at risk | `MAX_GRID_RISK_PERCENT` (15) |
| `gridRiskGuard.ts` daily loss | `DAILY_LOSS_LIMIT_EXCEEDED` | new entries | `MAX_DAILY_LOSS_MONEY` (500, in account currency, in-memory 24 h) |
| `gridRiskGuard.ts` margin | `MARGIN_REQUIREMENT_EXCEEDED` | grid deploys | `MIN_FREE_MARGIN_RATIO_PERCENT` (300) |
| regime (`checkMarketRegimeForGrid`) | `MARKET_REGIME_TRENDING` (**overridable**) | grid deploys | `ADX_TREND_THRESHOLD` (25) |
| `slippageGuard.ts` | `SLIPPAGE_EXCEEDED` | EXECUTE_ORDER with `price` | `MAX_SLIPPAGE_PIPS` (10) |
| `zVwapRiskGuard.ts` | `ZVWAP_CONSECUTIVE_LOSS_LIMIT` | Z-VWAP deploys | `MAX_ZVWAP_CONSECUTIVE_LOSSES` (3) |
| `gridModifyRiskGuard.ts` | `GRID_RISK_EXCEEDED` | MODIFY_GRID moving `outerSL` (only when risk increases) | same cap |
| `maxLotLadderGuard.ts` | free-margin check; waives the drawdown guard for a FULL (100%) ladder only | DEPLOY_MAX_LOT_LADDER | — |

The pre-trade pipeline (`evaluatePreTradeGuards`) acts on `PRE_TRADE_GUARDED_TYPES` in `wsServer.ts`: EXECUTE_ORDER, DEPLOY_STRATEGY_X/Z_VWAP/N_NIGHT_SCALP/S_SWING, DEPLOY_MAX_LOT_LADDER and MODIFY_GRID. Other commands (REVERSE_ALL, ACTIVATE_DORMANT_GRID, RESCUE_HEDGE, …) bypass these guards today (open item in `next.md` §8).

All guards **fail open** when the data they need (balance, tick, symbol meta) isn't cached yet. That is the documented stance, so don't change it silently. Only codes listed in `OVERRIDABLE_GUARDS` can be bypassed with `overrideGuard`, and today that is just `MARKET_REGIME_TRENDING`. Capital-protection guards must never become overridable.

## Configuration (.env; template `vps_bridge/.env.example`)

- **Transport:** `WSS_PORT` (8443), `TLS_CERT_PATH`, `TLS_KEY_PATH`, `TLS_MIN_VERSION` (TLSv1.3), `TCP_HOST` (127.0.0.1), `TCP_PORT` (5555), `TCP_ALLOWED_IPS`, `HEARTBEAT_INTERVAL_MS` (3000).
- **Auth:** `HMAC_SECRET`, `HMAC_MAX_SKEW_MS` (code default 3000; `.env.example` says 15000), `JWT_SECRET`, `JWT_ISSUER`, `JWT_AUDIENCE`, `JWT_EXPIRES_IN_DAYS` (365). With `NODE_ENV=production`, missing or placeholder secrets make startup throw.
- **Risk:** `MAX_GRID_RISK_PERCENT`, `MAX_SLIPPAGE_PIPS`, `MAX_DRAWDOWN_PERCENT`, `MAX_ACCOUNT_DRAWDOWN_PERCENT` (fallback for the risk budget when no EA_CONFIG is cached), `MAX_DAILY_LOSS_MONEY`, `MIN_FREE_MARGIN_RATIO_PERCENT`, `MAX_ZVWAP_CONSECUTIVE_LOSSES`, `ADX_TREND_THRESHOLD`, `REGIME_STALE_AFTER_MS`, `STRUCTURE_STALE_AFTER_MS`.
- **Logging:** `LOG_LEVEL`, `LOG_FILE`, `LOG_MAX_FILE_BYTES`, `SENTRY_DSN`.
- **Assistant:** `ASSISTANT_LLM_PROVIDER`, `_API_KEY`, `_MODEL`, `_BASE_URL`, `_TIMEOUT_MS`, `ASSISTANT_MAX_REQUESTS_PER_MINUTE` (6), `ASSISTANT_MAX_TOOL_ROUNDS` (5), `ASSISTANT_TOTAL_TIMEOUT_MS` (60000). The feature is off when the key is unset.
- **News:** `NEWS_PROVIDER`, `NEWS_API_KEY`, `NEWS_*` timing/limits.
- **Notifier:** `TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_ID`, `DISCORD_WEBHOOK_URL`, `CRITICAL_EVENT_DEDUPE_WINDOW_MS`, `CRITICAL_EVENT_TIMEOUT_MS`.
- **Journal / supervisor:** `TRADE_JOURNAL_ENABLED`, `TRADE_JOURNAL_DIR`, `BRIDGE_CONTROL_FILE`, `BRIDGE_STATUS_FILE`.
- **Trading plan:** `TRADING_PLAN_PATH` (`./data/trading-plans.json`).
- **Equity history:** `EQUITY_HISTORY_ENABLED` (true), `EQUITY_HISTORY_DIR` (`./data/equity`), `EQUITY_HISTORY_INTERVAL_SEC` (300, floor 60).
- **Terminal provisioning:** `TERMINAL_TEMPLATE_DIR` (required to enable it), `TERMINALS_ROOT_DIR`, `TERMINAL_PRESETS_DIR`, `TERMINAL_EA_DIR`, `TERMINAL_AUTO_CONFIGURE_EXPERTS`, `TERMINAL_SERVER_SOURCES` + `TERMINAL_SCAN_INSTALLED_TERMINALS` (where a new account's server list may be borrowed from, see `terminals/serverListDiscovery.ts`), `TERMINAL_SYNC_PROGRAM_FILES` (default on: newest MT5 build copied into each terminal before it starts, see `terminals/programFileSync.ts`), `TERMINAL_REGISTRY_PATH`, `TERMINAL_STORE_PASSWORDS_INSECURE` (**testing only**: stores plaintext passwords), `MAX_MANAGED_TERMINALS` (10), `TERMINAL_LOGIN_TIMEOUT_MS` (120 s), `TERMINAL_INI_DELETE_AFTER_MS`, `TERMINAL_MAX_REQUESTS_PER_MINUTE`.

## Scripts and running (`package.json`)

`dev` (ts-node-dev), `build` (tsc → `dist/`), `start` (runs `dist/index.js`), `supervise`, `typecheck`, `lint`, `test` (vitest), `test:watch`, `issue-token`.

`npm start` runs **compiled** `dist/`. An update needs all of `git pull` → `npm install` → `npm run build` → restart. A stale `dist/` rejects new fields with `INVALID_ENVELOPE: / must NOT have additional properties`.

## Tests (`vps_bridge/test/`, vitest)

- These need no MT5 and no certs. `mock_mt5_server.ts` (`MockMt5Terminal`) plays the EA client, and `tcpBridge.mockMt5.test.ts` covers relay integration.
- Guard boundary tests: `gridRiskGuard`, `slippageGuard`, `drawdownGuard`, `gridModifyRiskGuard`, `zVwapRiskGuard`, `overridableGuards`, `tradeCopierGuards`.
- Each command schema has a `*Schema.test.ts`. Security is covered by `hmac`, `nonceCache`, `jwt` and `ipAllowlist` tests.
- `vitest.config.ts` `test.env` pins `HMAC_SECRET`, `JWT_SECRET`, the risk caps and `TCP_PORT`. Set test env there, not in test files, because `config.ts` reads env at import.

## Gotchas

- Adding a command means `MESSAGE_TYPES` + schema + `validator.ts` + (if it reaches MT5) `forwardedToEa`. Otherwise it ACKs green and does nothing. Use the wire-command skill.
- EA-originated frames (TICK, MARKET_REGIME, MTF_STRUCTURE, …) are not schema-validated on ingest. `wsServer.ts` narrows them defensively before caching.
- `MTF_STRUCTURE` must never feed a guard or an automatic entry. It is advisory only.
- Large-file split plans and open bridge issues are in `next.md` §8 and §10.
