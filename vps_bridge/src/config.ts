import "dotenv/config";
import path from "node:path";
import { envString } from "./utils/envString";

const isProd = process.env.NODE_ENV === "production";

// Numeric env vars: unset or blank falls back to the default; anything else
// must parse to a finite number or startup fails. Plain Number(env ?? d) let
// "3s" become NaN (every NaN comparison is false, so the HMAC skew check, the
// nonce cache and the risk guards all silently stopped enforcing) and "" become
// 0 (which disables the drawdown and daily-loss caps).
function envNumber(name: string, fallback: number): number {
  const raw = process.env[name];
  if (raw === undefined || raw.trim() === "") return fallback;
  const value = Number(raw);
  if (!Number.isFinite(value)) {
    throw new Error(`${name} must be a finite number, got "${raw}"`);
  }
  return value;
}

const hmacSecret = process.env.HMAC_SECRET;
if (!hmacSecret) {
  if (isProd) {
    throw new Error("HMAC_SECRET must be set in production");
  }
  // eslint-disable-next-line no-console
  console.warn(
    "[config] HMAC_SECRET not set - using an insecure development default. Do not use this in production."
  );
}

// The .env.example placeholders. A .env copied from the template without
// replacing them is as bad as an unset secret: the value is public.
const PLACEHOLDER_SECRETS = new Set([
  "change-me-to-a-long-random-secret",
  "change-me-to-a-different-long-random-secret",
]);
for (const [name, value] of [
  ["HMAC_SECRET", hmacSecret],
  ["JWT_SECRET", process.env.JWT_SECRET],
] as const) {
  if (value !== undefined && PLACEHOLDER_SECRETS.has(value)) {
    if (isProd) {
      throw new Error(`${name} is still the .env.example placeholder; set a real secret`);
    }
    // eslint-disable-next-line no-console
    console.warn(`[config] ${name} is still the .env.example placeholder. Do not use this in production.`);
  }
}

const jwtSecret = process.env.JWT_SECRET;
if (!jwtSecret) {
  if (isProd) {
    throw new Error("JWT_SECRET must be set in production");
  }
  // eslint-disable-next-line no-console
  console.warn(
    "[config] JWT_SECRET not set - using an insecure development default. Do not use this in production."
  );
}

// Unlike hmac/jwt above, there is no sane fallback for a third-party LLM API
// key, and unlike those two the assistant is an optional feature, not load-
// bearing security -- so an unset key never throws, in prod or otherwise. It
// just means Q_ASSISTANT answers ASSISTANT_UNAVAILABLE (wsServer.ts) instead
// of the bridge failing to start over a feature the trader may not want.
const assistantProviderRaw = process.env.ASSISTANT_LLM_PROVIDER;
const assistantApiKey = process.env.ASSISTANT_LLM_API_KEY;
if (assistantApiKey && assistantProviderRaw !== "anthropic" && assistantProviderRaw !== "openai_compatible") {
  // eslint-disable-next-line no-console
  console.warn(
    `[config] ASSISTANT_LLM_API_KEY is set but ASSISTANT_LLM_PROVIDER is "${assistantProviderRaw}" (expected "anthropic" or "openai_compatible") -- the assistant will report ASSISTANT_UNAVAILABLE until this is fixed.`
  );
}

const assistantBaseUrlRaw = process.env.ASSISTANT_LLM_BASE_URL;
if (assistantBaseUrlRaw && /\s/.test(assistantBaseUrlRaw.trim())) {
  // eslint-disable-next-line no-console
  console.warn(
    `[config] ASSISTANT_LLM_BASE_URL contains whitespace ("${assistantBaseUrlRaw}") -- it will be stripped, but fix the .env value.`
  );
}

// News feed (docs/NEWS_FEED_PLAN.md): tier-two optional feature, same
// posture as the assistant above -- an unset/unrecognised NEWS_PROVIDER
// never throws, in prod or otherwise, it just means GET_NEWS answers
// NEWS_UNAVAILABLE instead of the bridge failing to start. Warn (not throw)
// when NEWS_API_KEY is set but the provider name isn't recognised, so an
// operator who typo'd it sees the exact symptom rather than silent
// unavailability.
const newsProviderRaw = process.env.NEWS_PROVIDER;
const newsApiKey = process.env.NEWS_API_KEY;
const KNOWN_NEWS_PROVIDERS = new Set(["gdelt"]);
if (newsProviderRaw && !KNOWN_NEWS_PROVIDERS.has(newsProviderRaw)) {
  // eslint-disable-next-line no-console
  console.warn(
    `[config] NEWS_PROVIDER is "${newsProviderRaw}", which this bridge does not recognise -- GET_NEWS will report NEWS_UNAVAILABLE until this is fixed. Known providers: ${[...KNOWN_NEWS_PROVIDERS].join(", ")}.`
  );
}
if (newsApiKey && newsProviderRaw === "gdelt") {
  // eslint-disable-next-line no-console
  console.warn(
    "[config] NEWS_API_KEY is set but NEWS_PROVIDER=gdelt, which is keyless and ignores it -- unset NEWS_API_KEY or double-check NEWS_PROVIDER."
  );
}

// Mirrors package.json's "version" -- bump both together on every release
// (see CLAUDE.md's Versioning Policy). Not imported from package.json
// directly: that file sits outside tsconfig.json's rootDir ("src").
export const BRIDGE_VERSION = "1.47.0";

export const config = {
  env: envString("NODE_ENV") ?? "development",
  wss: {
    port: envNumber("WSS_PORT", 8443),
    tlsCertPath: path.resolve(envString("TLS_CERT_PATH") ?? "./certs/server.crt"),
    tlsKeyPath: path.resolve(envString("TLS_KEY_PATH") ?? "./certs/server.key"),
    // Phase 8 hardening: pin the minimum negotiated TLS version. Defaults to
    // 1.3; only relax to "TLSv1.2" via env if a client's TLS stack genuinely
    // can't do 1.3 -- never disable version pinning entirely.
    tlsMinVersion: (envString("TLS_MIN_VERSION") ?? "TLSv1.3") as "TLSv1.2" | "TLSv1.3",
  },
  tcp: {
    host: envString("TCP_HOST") ?? "127.0.0.1",
    port: envNumber("TCP_PORT", 5555),
    // Phase 8 hardening: only these remote IPs may complete the EA's INIT
    // handshake (src/security/ipAllowlist.ts). Defaults to loopback-only,
    // matching the existing TCP_HOST=127.0.0.1 default -- widen this (and
    // TCP_HOST, to actually bind somewhere reachable) only if the MT5
    // terminal runs on a separate host from the bridge.
    allowedIps: (envString("TCP_ALLOWED_IPS") ?? "127.0.0.1,::1")
      .split(",")
      .map((ip) => ip.trim())
      .filter(Boolean),
  },
  hmac: {
    secret: hmacSecret ?? "dev-only-insecure-secret-change-me",
    maxSkewMs: envNumber("HMAC_MAX_SKEW_MS", 3000),
  },
  idempotency: {
    // How long an ACKed msgId (the app's offline-queue idempotency key) is
    // remembered, so a retransmission is answered with the original ACK
    // instead of executing twice. Must be at least the app's
    // AppConfig.commandQueueMaxAge, or a late retry outlives its record.
    ttlMs: envNumber("IDEMPOTENCY_TTL_MS", 60 * 60 * 1000),
    // Hard cap on remembered msgIds; the oldest are evicted first.
    maxEntries: envNumber("IDEMPOTENCY_MAX_ENTRIES", 10000),
  },
  auth: {
    // Phase 8: JWT bearer-token auth gating the WSS handshake itself, on
    // top of (not instead of -- CLAUDE.md requires HMAC on every payload
    // regardless) per-message HMAC signing: JWT authenticates "this is a
    // paired device", HMAC then authenticates/integrity-protects each
    // individual command. Same dev-fallback posture as hmac.secret above.
    jwtSecret: jwtSecret ?? "dev-only-insecure-jwt-secret-change-me",
    issuer: process.env.JWT_ISSUER ?? "mtx-vps-bridge",
    audience: process.env.JWT_AUDIENCE ?? "mtx-android-app",
    // Default validity for tokens minted by scripts/issue-token.ts.
    defaultExpiresInDays: envNumber("JWT_EXPIRES_IN_DAYS", 365),
  },
  heartbeat: {
    intervalMs: envNumber("HEARTBEAT_INTERVAL_MS", 3000),
  },
  logging: {
    // pino level name: "debug" | "info" | "warn" | "error" (also accepts
    // "trace"/"fatal"/"silent", pino's full level set).
    level: envString("LOG_LEVEL") ?? (isProd ? "info" : "debug"),
    // Log file mirrored alongside stdout, so a crash's stack trace survives
    // the console window closing (scheduled-task runs). Relative paths
    // resolve against the working directory (the bridge folder). Empty
    // disables it; off under the test runner so tests never write it.
    file:
      process.env.LOG_FILE !== undefined
        ? process.env.LOG_FILE
        : process.env.VITEST || process.env.NODE_ENV === "test"
          ? ""
          : "logs/bridge.log",
    // Rolled to <file>.1 at startup once larger than this.
    maxFileBytes: envNumber("LOG_MAX_FILE_BYTES", 20 * 1024 * 1024),
  },
  sentry: {
    // Unset disables Sentry entirely (index.ts skips Sentry.init) -- error
    // reporting is opt-in via deployment config, never required to run the
    // bridge locally.
    dsn: process.env.SENTRY_DSN,
  },
  risk: {
    // Hard ceiling on DEPLOY_STRATEGY_X's totalRiskPercent, enforced by the
    // bridge independent of (and in addition to) the EA's own hard lot cap
    // (CLAUDE.md: "Enforce hard position-size limits ... inside the MQL5 EA
    // directly" -- this is the bridge-side layer of that same defense).
    maxGridRiskPercent: envNumber("MAX_GRID_RISK_PERCENT", 15),
    // Max-slippage guard (risk/slippageGuard.ts): rejects EXECUTE_ORDER if
    // its client-observed price has drifted more than this many pips from
    // the broker's live tick by the time it reaches the bridge.
    maxSlippagePips: envNumber("MAX_SLIPPAGE_PIPS", 10),
    // Max-drawdown guard (risk/drawdownGuard.ts): hard-blocks new
    // EXECUTE_ORDER/DEPLOY_STRATEGY_X commands once an account's floating
    // loss exceeds this percent of its balance. <=0 disables the guard
    // entirely, mirroring maxDailyLossMoney below -- kept aligned with the
    // EA's own equity kill-switch ceiling (see maxAccountDrawdownPercent).
    maxDrawdownPercent: envNumber("MAX_DRAWDOWN_PERCENT", 80),
    // Free Margin Ratio guard (risk/gridRiskGuard.ts's
    // checkGridMarginRequirement): rejects a DEPLOY_STRATEGY_X whose
    // estimated total margin requirement across every proposed grid level
    // would leave free margin below this percent of that requirement
    // (Phase RISK: "Reject deployment payloads if Free Margin Ratio < 300%").
    minFreeMarginRatioPercent: envNumber("MIN_FREE_MARGIN_RATIO_PERCENT", 300),
    // Rolling 24h daily-loss cap (risk/gridRiskGuard.ts's
    // checkDailyLossLimit + DailyRealizedLossTracker): hard-blocks new
    // EXECUTE_ORDER/DEPLOY_STRATEGY_X commands once an account's realized
    // loss over the trailing 24 hours exceeds this many units of account
    // currency. 0 (or negative) disables the check -- unlike the
    // percent-based guards above, a money ceiling is account-size-relative
    // and has no universally sane always-on default.
    maxDailyLossMoney: envNumber("MAX_DAILY_LOSS_MONEY", 500),
    // The account-level hard drawdown ceiling the whole ecosystem is built
    // around (CLAUDE.md / the EA's own equity kill-switch, and the app's
    // persistent "SAFETY: n% MAX DRAWDOWN" badge, which renders whatever
    // this resolves to). The bridge does not
    // enforce this one itself -- the EA's local kill-switch does, latched
    // and independent of any network hop -- it's read here only so the
    // Smart Strategy Recommendation Engine can size the risk budget it
    // suggests against the same number the trader already sees. This is the
    // advisory fallback used only when no EA_CONFIG has been cached yet for
    // the account; the EA's live value (which can be 0 = disabled) always
    // takes precedence once seen -- see strategyRecommender.ts's
    // computeRiskBudget.
    maxAccountDrawdownPercent: envNumber("MAX_ACCOUNT_DRAWDOWN_PERCENT", 80),
    // High-Frequency Risk Guard (risk/zVwapRiskGuard.ts): blocks further
    // DEPLOY_STRATEGY_Z_VWAP deploys for an account once this many
    // consecutive realized losses on that strategy land on the same server
    // day, until midnight server time.
    maxZVwapConsecutiveLosses: envNumber("MAX_ZVWAP_CONSECUTIVE_LOSSES", 3),
  },
  analysis: {
    // Smart Strategy Recommendation Engine (analysis/strategyRecommender.ts):
    // the ADX level at/above which a market counts as trending, so a Grid
    // deploy is discouraged in favour of a Pullback entry. MUST be kept in
    // step with the EA's own InpRegimeAdxTrendThreshold
    // (mt5_ea/MarketRegimeAnalyzer.mqh) -- the EA applies it to decide the
    // regime it broadcasts, this applies it to the raw ADX that came with
    // that broadcast, and the two disagreeing just makes the app's
    // recommendation more conservative than the EA's own verdict, never
    // less (see recommendStrategy's doc comment).
    adxTrendThreshold: envNumber("ADX_TREND_THRESHOLD", 25),
    // A cached MARKET_REGIME older than this is still returned by
    // GET_REGIME_SNAPSHOT, but flagged `stale` so the app can say "this
    // reading is from N minutes ago" instead of presenting it as live. The
    // EA rebroadcasts at least once a minute (InpRegimeBroadcastSeconds),
    // so anything past a few minutes means the EA link is degraded.
    regimeStaleAfterMs: envNumber("REGIME_STALE_AFTER_MS", 5 * 60 * 1000),
    // Multi-Timeframe Structure & POI Engine (analysis/structureSnapshot.ts):
    // the same idea as regimeStaleAfterMs, but a longer window because the
    // EA's structural broadcast is far slower -- InpMtfBroadcastSeconds
    // (mt5_ea/MtfStructureAnalyzer.mqh) defaults to 300s against the regime
    // analyzer's 60s, since D1/H4 structure does not move minute to minute.
    // Reusing the 5-minute regime threshold here would flag a perfectly
    // healthy reading as stale on most polls. Keep this comfortably above
    // InpMtfBroadcastSeconds; 15 minutes is three broadcast intervals, so it
    // only trips once the EA link has actually degraded.
    structureStaleAfterMs: envNumber("STRUCTURE_STALE_AFTER_MS", 15 * 60 * 1000),
  },
  assistant: {
    // "anthropic" | "openai_compatible" | undefined (feature off). The
    // openai_compatible adapter also covers any Chat Completions-shaped
    // endpoint (OpenAI itself, Groq, Together, a self-hosted gateway) via
    // baseUrl -- see src/assistant/providerFactory.ts.
    provider:
      assistantProviderRaw === "anthropic" || assistantProviderRaw === "openai_compatible"
        ? assistantProviderRaw
        : undefined,
    apiKey: assistantApiKey,
    model: process.env.ASSISTANT_LLM_MODEL,
    // Only meaningful for openai_compatible -- the Anthropic adapter always
    // targets Anthropic's own API. Unset falls back to OpenAI's own base URL
    // (src/assistant/openAiCompatibleProvider.ts).
    baseUrl: process.env.ASSISTANT_LLM_BASE_URL,
    requestTimeoutMs: envNumber("ASSISTANT_LLM_TIMEOUT_MS", 20_000),
    // Per-connection cap, not global -- an LLM call has real per-request
    // cost, unlike everything else this bridge relays. Deliberately coarse
    // (a fixed window count, not a token bucket): this only needs to stop a
    // runaway client loop, not shape traffic precisely.
    maxRequestsPerMinutePerConnection: envNumber("ASSISTANT_MAX_REQUESTS_PER_MINUTE", 6),
    // How many times one question may have the model request data lookups
    // (assistant/tools.ts) before it is told to answer with what it has. Each
    // round is a billed provider call, so this -- not the per-minute question
    // cap -- is what bounds the cost of a single question.
    maxToolRounds: envNumber("ASSISTANT_MAX_TOOL_ROUNDS", 5),
    // Wall-clock budget for one question across all its provider calls
    // (requestTimeoutMs above still caps each individual call).
    totalTimeoutMs: envNumber("ASSISTANT_TOTAL_TIMEOUT_MS", 60_000),
  },
  news: {
    // "gdelt" (keyless) | any other string (feature off) | undefined
    // (feature off). See news/providerFactory.ts.
    provider: newsProviderRaw,
    apiKey: newsApiKey,
    requestTimeoutMs: envNumber("NEWS_REQUEST_TIMEOUT_MS", 15_000),
    // How often news/newsPoller.ts refetches both the calendar and
    // headlines. 15 minutes: a calendar changes hourly at most and
    // headlines are not a real-time ticker here (docs/NEWS_FEED_PLAN.md's
    // "purely informational" stance) -- this only needs to stay ahead of
    // how often a trader is likely to reopen the Analytics tab.
    refreshIntervalMs: envNumber("NEWS_REFRESH_INTERVAL_MS", 15 * 60 * 1000),
    // Same "flag, don't evict" stance as regimeStaleAfterMs: a cached
    // reading older than this is still returned by GET_NEWS, flagged
    // `stale`, rather than dropped. Comfortably above refreshIntervalMs so
    // one missed refresh doesn't immediately read as stale.
    staleAfterMs: envNumber("NEWS_STALE_AFTER_MS", 45 * 60 * 1000),
    // Per-connection cap, not global -- same reasoning as
    // assistant.maxRequestsPerMinutePerConnection, with its own counter
    // (checkNewsRateLimit) so a burst of GET_NEWS calls can't starve the
    // assistant's or trade-text's budget or vice versa.
    maxRequestsPerMinutePerConnection: envNumber("NEWS_MAX_REQUESTS_PER_MINUTE", 12),
  },
  criticalEventNotifier: {
    // Off by default -- both unset means the notifier is a no-op, same
    // "additive, nothing to configure to keep today's behavior" convention
    // as the assistant/news sections above. Either channel works; both may
    // be set to notify on both.
    telegramBotToken: process.env.TELEGRAM_BOT_TOKEN,
    telegramChatId: process.env.TELEGRAM_CHAT_ID,
    discordWebhookUrl: process.env.DISCORD_WEBHOOK_URL,
    // How long one (accountId, kind) pair is suppressed after firing, so a
    // flapping connection or a kill-switch that trips repeatedly in one
    // session can't spam the channel -- the same alert-storm concern
    // android_app's own alert rules already guard against with edge-
    // triggering and cooldowns.
    dedupeWindowMs: envNumber("CRITICAL_EVENT_DEDUPE_WINDOW_MS", 60_000),
    requestTimeoutMs: envNumber("CRITICAL_EVENT_TIMEOUT_MS", 10_000),
  },
  terminals: {
    // Terminal provisioning (terminals/terminalProvisioner.ts): ADD_ACCOUNT /
    // RESTART_TERMINAL from the app. Off unless TERMINAL_TEMPLATE_DIR is set
    // -- same opt-in posture as the assistant/news sections above, and the
    // bridge behaves exactly as before this feature existed without it.
    //
    // The template is ONE portable MT5 install set up by hand once: Algo
    // Trading allowed, 127.0.0.1 in the Expert Advisors allow-list, and
    // BridgeEA.ex5 compiled into its MQL5\Experts. Those settings are
    // GUI-only (/config: cannot set them -- see run-headless.ps1), so every
    // clone inherits them by being a copy of a folder that already has them.
    templateDir: envString("TERMINAL_TEMPLATE_DIR") ? path.resolve(envString("TERMINAL_TEMPLATE_DIR")!) : undefined,
    // One clone per account lives at <rootDir>/<login>/.
    rootDir: path.resolve(envString("TERMINALS_ROOT_DIR") ?? "./terminals"),
    // mt5_ea/configs/*.set, copied into each clone's MQL5\Presets on every
    // launch so a redeployed preset takes effect on the next restart.
    presetsDir: path.resolve(envString("TERMINAL_PRESETS_DIR") ?? "../mt5_ea/configs"),
    // Folder with the freshly compiled BridgeEA.ex5, copied into each clone's
    // MQL5\Experts on every launch so new accounts (and restarts) always run
    // the current EA. Falls back to the template's own copy if absent.
    eaDir: path.resolve(envString("TERMINAL_EA_DIR") ?? "../mt5_ea"),
    // Pre-sets Algo Trading in each clone's config/common.ini and carries the
    // template's (MT5-encoded) 127.0.0.1 allow-list into it before launch. Set to "false" to leave them to the template.
    autoConfigureExperts: process.env.TERMINAL_AUTO_CONFIGURE_EXPERTS !== "false",
    // A new account's terminal needs a server list (config\servers.dat) that
    // knows its broker's server. When its copy of the template's list shows
    // no sign of that, the bridge borrows the surest one on this VPS --
    // another account's terminal, an installed MT5 -- read-only
    // (terminals/serverListDiscovery.ts). These are more MT5 folders (an
    // install or a data folder) to look in, separated by ";".
    serverListDirs: (envString("TERMINAL_SERVER_SOURCES") ?? "")
      .split(";")
      .map((dir) => dir.trim())
      .filter((dir) => dir.length > 0)
      .map((dir) => path.resolve(dir)),
    // Also look in MT5 installed on this machine (%APPDATA%\MetaQuotes\Terminal\*
    // and %ProgramFiles%\*). Set to "false" to look only at the template,
    // the accounts' terminals and TERMINAL_SERVER_SOURCES.
    scanInstalledTerminals: process.env.TERMINAL_SCAN_INSTALLED_TERMINALS !== "false",
    // MT5's LiveUpdate installs a new build into each terminal at its next
    // start, asking for administrator permission where UAC is on. Before a
    // launch the bridge copies the newest build it finds (the template's, or
    // one an account's terminal installed) into the template and that
    // terminal, so a new build is installed once per VPS, not once per
    // terminal (terminals/programFileSync.ts). Only top-level programs move,
    // never a folder. Set to "false" to leave every terminal to update itself.
    syncProgramFiles: process.env.TERMINAL_SYNC_PROGRAM_FILES !== "false",
    // Login/server/preset per managed account -- never the password.
    registryPath: path.resolve(envString("TERMINAL_REGISTRY_PATH") ?? "./data/terminals.json"),
    // Each MT5 terminal holds a few hundred MB of RAM; this stops a runaway
    // client (or a typo loop) from exhausting the VPS.
    maxTerminals: envNumber("MAX_MANAGED_TERMINALS", 10),
    // TODO(security): TESTING ONLY. Keeps each added account's password in
    // PLAINTEXT in registryPath so restarts and VPS reboots can log in again
    // without it being re-typed. Off unless explicitly enabled; must be
    // replaced with an encrypted store (Windows DPAPI) or removed before
    // production -- see next.md section 8.
    storePasswordsInsecure: (process.env.TERMINAL_STORE_PASSWORDS_INSECURE ?? "false") === "true",
    // How long a launched terminal has to log in and get its EA connected
    // before it counts as failed. A first launch of a fresh clone also
    // fetches the broker's server list, so this is generous.
    loginTimeoutMs: envNumber("TERMINAL_LOGIN_TIMEOUT_MS", 120_000),
    // How long the startup ini (which holds the plaintext password) stays
    // on disk when no EA connection arrives first -- same 20s grace
    // run-headless.ps1 gives the terminal to read it.
    iniDeleteAfterMs: envNumber("TERMINAL_INI_DELETE_AFTER_MS", 20_000),
    // Per-connection cap on ADD_ACCOUNT + RESTART_TERMINAL together; each
    // one spawns or kills a whole terminal.
    maxRequestsPerMinutePerConnection: envNumber("TERMINAL_MAX_REQUESTS_PER_MINUTE", 6),
  },
  alertRules: {
    // Bridge-side alert rules (alerts/alertRuleStore.ts): the trader's
    // price/trend/P&L rules plus their edge-trigger state, so a restart
    // neither forgets them nor re-fires one already met.
    path: path.resolve(envString("ALERT_RULES_PATH") ?? "./data/alert-rules.json"),
  },
  tradingPlan: {
    // The trader's own rules per account and where each account stands
    // against them (plan/tradingPlanStore.ts). Durable on purpose: a
    // restart must neither forget a plan nor lift a lock.
    path: path.resolve(envString("TRADING_PLAN_PATH") ?? "./data/trading-plans.json"),
  },
  tradeJournal: {
    // Deliberate, narrowly-scoped exception to this bridge otherwise being
    // purely in-memory (see risk/gridRiskGuard.ts's DailyRealizedLossTracker
    // doc comment) -- one durable append-only log of fills/closes, nothing
    // else. Off switch included for anyone who doesn't want the disk writes;
    // the bridge behaves exactly as it did before this feature existed when
    // disabled.
    enabled: (process.env.TRADE_JOURNAL_ENABLED ?? "true") !== "false",
    dir: path.resolve(envString("TRADE_JOURNAL_DIR") ?? "./data"),
  },
  equityHistory: {
    // The bridge's second durable log (persistence/equityJournal.ts): one
    // balance/equity sample per account per interval, taken from the
    // ACCOUNT_INFO frames the EA already sends. Same off switch stance as
    // the trade journal above -- disabled, the bridge writes nothing and
    // GET_EQUITY_HISTORY answers with an empty history.
    enabled: (process.env.EQUITY_HISTORY_ENABLED ?? "true") !== "false",
    // Its own folder, not TRADE_JOURNAL_DIR: one file per account per month
    // adds up, and they should not crowd the journals and registries there.
    dir: path.resolve(envString("EQUITY_HISTORY_DIR") ?? "./data/equity"),
    // Floored at a minute: the EA reports every second, and a sample per
    // second would be ~5 MB per account per day for no visible gain.
    intervalSec: Math.max(60, envNumber("EQUITY_HISTORY_INTERVAL_SEC", 300)),
  },
} as const;
