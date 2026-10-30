# Security model

## Contents
- Layers at a glance
- JWT (connection auth)
- HMAC (per-message auth)
- Why both
- Secrets and where they live
- Terminal provisioning risks
- Known gaps

## Layers at a glance

| Layer | Protects | Code |
|---|---|---|
| TLS (min 1.3) | Confidentiality on the phone↔VPS link | `wsServer.ts` HTTPS server, `TLS_*` env |
| JWT bearer on the WSS upgrade | *Who may connect* | `src/security/jwt.ts`, `verifyClient` in `wsServer.ts` |
| HMAC-SHA256 per message + timestamp + nonce | *Each command is authentic, untampered, fresh and not replayed* | `src/security/hmac.ts`, `canonicalJson.ts`, `nonceCache.ts`; app `core/security/hmac_signer.dart` |
| IP allowlist on TCP | Only local EAs reach the TCP port | `src/security/ipAllowlist.ts`, `TCP_ALLOWED_IPS` |
| Schema `additionalProperties: false` | No unknown fields, and dangerous fields unrepresentable (e.g. RESCUE_HEDGE has no `side`/`volume`) | `src/schemas/` |
| Risk guards | Capital protection | `src/risk/`, EA kill-switch |

## JWT (connection auth)

- HS256, signed with `JWT_SECRET`, with `iss`=`JWT_ISSUER` (`mtx-vps-bridge`), `aud`=`JWT_AUDIENCE` (`mtx-android-app`), `sub`=device id, `exp` (default 365 days) and optional `accounts: string[]`.
- Mint a token on the VPS in `vps_bridge/`: `npm run issue-token -- --sub my-phone [--days 365] [--accounts 123,456]`. Paste it into the app's setup screen. `setup-windows.ps1` also mints a first token (`-DeviceId`).
- `--accounts` scopes the device. It only receives those accounts' telemetry, and commands to other accounts get `ACCOUNT_NOT_AUTHORIZED`. Scoped tokens can't manage terminals (ADD_ACCOUNT etc.). An empty `--accounts ""` is refused rather than minting an unrestricted token.
- A bad token gets a real HTTP 401 at the upgrade. Reasons are `missing_token`, `malformed_token`, `expired`, `invalid_signature` and `invalid_claims`.
- **No per-token revocation store.** Revoking one device means rotating `JWT_SECRET`, which invalidates every token, and then re-issuing.

## HMAC (per-message auth)

- `HMAC-SHA256(HMAC_SECRET, "${type}.${timestamp}.${nonce}.${accountId}.${broadcast}.${canonicalPayload}")`, hex. `accountId` and `broadcast` are signed because they choose which real-money account trades (a wire-breaking change; bridge and app ship together).
- Timestamp window `HMAC_MAX_SKEW_MS` (code default 3000, `.env.example` 15000); nonce cache keeps 2 × skew.
- Optional envelope `msgId` (bridge 1.29+, app 2.48+): the offline queue's idempotency key, the same across retries while timestamp, nonce and signature are fresh each time. When present it is signed as `…${broadcast}.${msgId}.${canonicalPayload}`; when absent the format is unchanged. The bridge's `idempotencyCache.ts` (per device, `IDEMPOTENCY_TTL_MS`/`IDEMPOTENCY_MAX_ENTRIES`) replays the original ACK (`duplicate: true`) for an already-ACKed msgId instead of executing it. Errors are never cached.
- The secret is shared: it sits in the bridge's `.env` and in the app's secure storage, entered once on the setup screen.
- Cross-language reference vectors: `vps_bridge/test/hmac.test.ts` and `android_app/test/hmac_signer_test.dart`.

## Why both

- **JWT alone:** a stolen token could send forged or replayed trade commands. HMAC, skew and nonce block that.
- **HMAC alone:** anyone could open sockets and probe or flood the server. JWT rejects them before the socket opens, gives per-device identity, expiry and account scoping.
- **Keep the two secrets different**, so a leak of one leaves the other layer standing.

## Secrets and where they live

- `vps_bridge/.env` holds HMAC_SECRET, JWT_SECRET, TLS key paths, LLM/news API keys and notifier tokens. It is never committed. With `NODE_ENV=production` the bridge refuses to start on missing or placeholder secrets. In development it warns and uses an insecure default.
- The app keeps the URL, HMAC secret and JWT in `flutter_secure_storage` (Android Keystore). `--dart-define` values are only dev pre-fills. A `.mtxbak` backup encrypts them with the user's passphrase.
- The LLM API key lives only on the bridge. The assistant context is allow-listed and excludes the raw account id and the secrets.
- Generate secrets with `openssl rand -hex 32`. `setup-windows.ps1` does this automatically.

## Terminal provisioning risks

- The MT5 password sent in `ADD_ACCOUNT` is never logged or echoed. The startup ini is deleted after the EA connects or `TERMINAL_INI_DELETE_AFTER_MS`.
- **`TERMINAL_STORE_PASSWORDS_INSECURE=true` stores passwords in plaintext** in `data/terminals.json`. It is for testing only, and an open item replaces it with DPAPI (`next.md` §8, grep `TODO(security)`).
- Only the bridge's own clones (`<root>\<login>\terminal64.exe`) are ever stopped.

## Known gaps (from `next.md` §8; check before relying on them)

- The EA's TCP `INIT` is unauthenticated, so any local process can claim an `account_id`.
- EA-originated frames that feed guards aren't schema-validated.
- REVERSE_ALL, ACTIVATE_DORMANT_GRID, ENABLE_AUTO_STRATEGY and RESCUE_HEDGE skip drawdown/daily-loss guards.
- No `maxPayload` limit or send backpressure on WSS.
- App: the insecure-cert switch is available in release builds, and the App Lock PIN has no attempt limit.

Never weaken signing, skip verification or log secrets. CLAUDE.md forbids bypassing authentication.
