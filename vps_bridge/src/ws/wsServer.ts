import { readFileSync } from "node:fs";
import { createServer as createHttpsServer, type Server as HttpsServer } from "node:https";
import type { IncomingMessage } from "node:http";
import { randomUUID } from "node:crypto";
import { WebSocketServer, WebSocket, type RawData } from "ws";
import { config } from "../config";
import { createLogger } from "../logger";
import { verifySignedEnvelope, describeVerifyFailure, type SignedEnvelope } from "../security/hmac";
import { verifyAccessToken } from "../security/jwt";
import { NonceCache } from "../security/nonceCache";
import { IdempotencyCache } from "../security/idempotencyCache";
import { validateEnvelopeShape, validatePayloadForType } from "../schemas/validator";
import type {
  AccountInfoPayload,
  AddAccountPayload,
  AssistantResponsePayload,
  AutoStrategyStatusPayload,
  AvailableSymbolsPayload,
  BasketStatusPayload,
  DeployMaxLotLadderPayload,
  DeployStrategyXPayload,
  DeployStrategyZVwapPayload,
  DeployStrategyNNightScalpPayload,
  DeployStrategySSwingPayload,
  StrategyDeploysStatusPayload,
  EmergencyHaltPayload,
  ExecuteOrderPayload,
  GetRegimeSnapshotPayload,
  RegimeSnapshotPayload,
  GetStructureSnapshotPayload,
  GetTradeHistoryPayload,
  TradeHistoryEntryPayload,
  TradeHistoryPayload,
  GetEquityHistoryPayload,
  EquityHistoryPayload,
  SetTradingPlanPayload,
  TradingPlanStatePayload,
  MtfPoi,
  MtfStructurePayload,
  MarketRegimePayload,
  MarketWatchSymbolsBroadcast,
  MarketWatchSymbolsPayload,
  MessageType,
  ModifyGridPayload,
  NewsFeedPayload,
  QAssistantPayload,
  RestartTerminalPayload,
  SymbolExposurePayload,
  SymbolInfoPayload,
  TickPayload,
  TradeUpdatePayload,
} from "../schemas/types";
import {
  STRUCTURE_PRESETS as STRUCTURE_PRESET_VALUES,
  STRUCTURE_MACRO_BIASES,
  STRUCTURE_SWING_BIASES,
  STRUCTURE_ENTRY_BIASES,
  STRUCTURE_POI_KINDS,
} from "../schemas/types";
import { symbolCatalog, withResolvedSymbol } from "../utils/symbolMapper";
import { asRecord } from "../utils/asRecord";
import { recommendStrategy } from "../analysis/strategyRecommender";
import { buildStructureSnapshot } from "../analysis/structureSnapshot";
import { narrowFvgFields } from "../analysis/structureFvgs";
import { createAssistantProvider } from "../assistant/providerFactory";
import { buildAgentSystemPrompt } from "../assistant/promptBuilder";
import { runAssistantAgent } from "../assistant/agentLoop";
import { ASSISTANT_TOOL_DEFINITIONS, type AssistantDataSource } from "../assistant/tools";
import { createProposalSink, proposeSettingsChangeDefinition } from "../assistant/proposals";
import { LlmProviderError } from "../assistant/llmProvider";
import { createNewsProvider } from "../news/providerFactory";
import { NewsPoller } from "../news/newsPoller";
import { newsCache } from "../news/newsCache";
import {
  computeSymbolExposure,
  type ExposurePendingOrder,
  type ExposurePosition,
  type SymbolExposureMeta,
} from "../analysis/symbolExposure";
import {
  checkGridRisk,
  checkGridRiskTier,
  checkGridMarginRequirement,
  gridLevelPrices,
  GRID_RISK_TIER_PERCENT,
  checkDailyLossLimit,
  checkMarketRegimeForGrid,
  regimeIfForSymbol,
  DailyRealizedLossTracker,
} from "../risk/gridRiskGuard";
import { TradeJournal, type TradeJournalEntry } from "../persistence/tradeJournal";
import { TRADE_HISTORY_MAX_LIMIT } from "../schemas/getTradeHistory.schema";
import type { EquityHistoryResult, EquityJournal } from "../persistence/equityJournal";
import type { TradingPlanStore } from "../plan/tradingPlanStore";
import { invalidWindowReason, orderRiskPercent } from "../plan/tradingPlanGuard";
import { criticalEventNotifier, buildEmergencyHaltMessage, buildPlanBreakMessage } from "../notifications/criticalEventNotifier";
import { checkGridModifyRisk, type GridLeg } from "../risk/gridModifyRiskGuard";
import { checkSlippage, pipSizeFromDigits } from "../risk/slippageGuard";
import { checkDrawdown } from "../risk/drawdownGuard";
import { isOverridden } from "../risk/overridableGuards";
import { checkMaxLotLadderMargin, isLadderDrawdownOverride } from "../risk/maxLotLadderGuard";
import { ZVwapConsecutiveLossGuard } from "../risk/zVwapRiskGuard";
import { checkTradeZoneCapability, checkTradeZoneGeometry, checkTradeZoneNotBroadcast } from "../risk/tradeZoneGuard";
import { diffTradeZones, indexZones, narrowTradeZonesStatus } from "../alerts/tradeZoneAlerts";
import { ProvisioningError, type TerminalProvisioner } from "../terminals/terminalProvisioner";
import { writeControlCommand, readStatus } from "../supervisor";
import type { AlertRuleStore, FiredAlert } from "../alerts/alertRuleStore";
import type {
  AlertFiredPayload,
  DeployTradeZonePayload,
  SyncAlertRulesPayload,
  TradeZoneStatusEntry,
  TradeZonesStatusPayload,
} from "../schemas/types";

const logger = createLogger("wss");

// Allowed vocabularies for the EA-originated MTF_STRUCTURE frame. Kept as
// explicit sets rather than trusting the payload's own strings, so a future
// EA build emitting an unrecognized bias is dropped at the boundary instead
// of reaching the app as a state its enums can't represent.
const STRUCTURE_PRESETS = new Set<string>(STRUCTURE_PRESET_VALUES);
const MACRO_BIASES = new Set<string>(STRUCTURE_MACRO_BIASES);
const SWING_BIASES = new Set<string>(STRUCTURE_SWING_BIASES);
const ENTRY_BIASES = new Set<string>(STRUCTURE_ENTRY_BIASES);
const POI_KINDS = new Set<string>(STRUCTURE_POI_KINDS);

/**
 * The EA emits at most 5 (MTF_POI_MAX). The extra headroom absorbs a future
 * POI kind without a bridge change, while still bounding what a malformed or
 * runaway build can push into the connect-time replay burst.
 */
const MAX_RELAYED_POIS = 8;

/**
 * GET_EQUITY_HISTORY reads files, unlike the cache-answered reads around
 * it, so one connection may not ask in a tight loop. Generous for real use:
 * opening the screen, changing the range and comparing a dozen accounts
 * stays well under it.
 */
const EQUITY_HISTORY_MAX_REQUESTS_PER_MINUTE = 30;

const NO_EQUITY_HISTORY: EquityHistoryResult = { recordingSince: null, points: [], days: [], summary: null };

/** profit + commission + swap of a closing TRADE_UPDATE, each missing figure counted as 0. */
function netRealizedPnlOf(update: Partial<TradeUpdatePayload>): number {
  return (update.profit ?? 0) + (update.commission ?? 0) + (update.swap ?? 0);
}

/**
 * Sliding 60s rate limit, per clientId, over one request kind's timestamp
 * map. Records this attempt and returns whether it's allowed -- true also
 * records it, so a caller never needs a separate "now count it" step (and
 * can't forget to). Each kind (Q_ASSISTANT, GET_NEWS) keeps its own map and
 * limit, so they are counted separately.
 */
function checkSlidingMinute(timestampsByClient: Map<string, number[]>, clientId: string, maxPerMinute: number): boolean {
  const now = Date.now();
  const windowStart = now - 60_000;
  const recent = (timestampsByClient.get(clientId) ?? []).filter((ts) => ts > windowStart);

  if (recent.length >= maxPerMinute) {
    timestampsByClient.set(clientId, recent);
    return false;
  }

  recent.push(now);
  timestampsByClient.set(clientId, recent);
  return true;
}

/**
 * Consecutive heartbeat intervals a client may go without a pong before its
 * socket is terminated as unresponsive. 1 (the previous behaviour) meant a
 * single delayed reply -- ordinary event-loop jitter under load, or a brief
 * network blip -- was enough to drop a perfectly live app connection. 2
 * doubles the grace period (default ~6s) while still catching a truly dead
 * client promptly. See tcpBridge.ts's MISSED_HEARTBEAT_LIMIT for the mirrored
 * EA-side fix.
 */
const MISSED_HEARTBEAT_LIMIT = 2;

interface ClientState {
  id: string;
  missedHeartbeats: number;
  /** JWT `sub` claim of the paired device that authenticated this connection (see verifyAccessToken). */
  deviceId: string;
  /**
   * Account scope from this device's token, or undefined for an
   * unrestricted device. See AccessTokenClaims.accounts -- undefined is the
   * single-trader default and keeps pre-existing tokens working unchanged.
   */
  accounts?: ReadonlySet<string>;
}

/** Request object as seen inside the `connection` event, after `verifyClient` has stamped it with the authenticated device id. */
interface AuthenticatedRequest extends IncomingMessage {
  deviceId?: string;
  deviceAccounts?: string[];
}

export interface MessageMeta {
  clientId: string;
  /** JWT `sub` claim of the paired device that authenticated this connection -- stable across reconnects, unlike clientId. */
  deviceId: string;
  timestamp: number;
  /** Which MT5 terminal this command targets; undefined when `broadcast` is true or there's a single terminal. */
  accountId?: string;
  /** Trade Copier mode: fan this command out to every connected terminal. */
  broadcast: boolean;
  /** Bridge wall-clock time this message cleared HMAC/nonce/schema/risk validation, i.e. Phase 7's t_vps_received hop -- relay.ts forwards it on to the EA. */
  vpsReceivedMs: number;
  /**
   * Trade Copier broadcast only: the terminals whose pre-trade guards passed,
   * which are the only ones relay.ts may deliver to. Undefined means "every
   * connected terminal" (a broadcast type with no guards).
   */
  deliveryTargets?: string[];
  /** Trade Copier broadcast only: each target's own guard-checked copy of the payload (symbol-resolved, `is_dormant` applied per account). */
  payloadByAccount?: ReadonlyMap<string, unknown>;
}

/** A pre-trade guard's refusal: the ERROR frame to send for it. */
interface GuardRejection {
  code: string;
  reason: string | undefined;
  /** deployId/orderId/ladderId the app correlates the ERROR with. */
  correlationId: string | undefined;
}

/** Command types the pre-trade guards in [WsRelayServer.evaluatePreTradeGuards] act on. */
const PRE_TRADE_GUARDED_TYPES: ReadonlySet<string> = new Set([
  "EXECUTE_ORDER",
  "DEPLOY_STRATEGY_X",
  "DEPLOY_STRATEGY_Z_VWAP",
  "DEPLOY_STRATEGY_N_NIGHT_SCALP",
  "DEPLOY_STRATEGY_S_SWING",
  "DEPLOY_MAX_LOT_LADDER",
  "MODIFY_GRID",
  "DEPLOY_TRADE_ZONE",
]);

/** Order-placing types whose `symbol` must exist on the target terminal (see checkSymbolAvailable). MODIFY_GRID is excluded: it addresses a running grid, not a new symbol. */
const SYMBOL_STRICT_TYPES: ReadonlySet<string> = new Set([
  "EXECUTE_ORDER",
  "DEPLOY_STRATEGY_X",
  "DEPLOY_STRATEGY_Z_VWAP",
  "DEPLOY_STRATEGY_N_NIGHT_SCALP",
  "DEPLOY_STRATEGY_S_SWING",
  "DEPLOY_MAX_LOT_LADDER",
  "DEPLOY_TRADE_ZONE",
]);

/**
 * Zone commands. A zone belongs to one terminal, so none may be broadcast
 * (Trade Copier). Capability-gated ones open new exposure; PAUSE and REMOVE
 * are protective and deliberately never gated or refused.
 */
const TRADE_ZONE_TYPES: ReadonlySet<string> = new Set([
  "DEPLOY_TRADE_ZONE",
  "PAUSE_TRADE_ZONE",
  "RESUME_TRADE_ZONE",
  "REMOVE_TRADE_ZONE",
]);
const TRADE_ZONE_EXPOSURE_TYPES: ReadonlySet<string> = new Set(["DEPLOY_TRADE_ZONE", "RESUME_TRADE_ZONE"]);

/**
 * Command types the trader's own plan (plan/tradingPlanStore.ts) can refuse:
 * everything that opens NEW exposure. Wider than the set above on purpose --
 * REVERSE_ALL, ACTIVATE_DORMANT_GRID and ENABLE_AUTO_STRATEGY open positions
 * too. Deliberately absent:
 *   - MODIFY_GRID: a trader must be able to tighten a running grid during a
 *     lock, and its own risk guard already bounds any increase.
 *   - RESCUE_HEDGE and START_PROFIT_CYCLE: they manage a position the trader
 *     already holds; refusing them would leave a loser unhedged.
 *   - every close, reduce, stop, breakeven and cancel command: a plan must
 *     never stand between a trader and getting out.
 */
const PLAN_ENTRY_TYPES: ReadonlySet<string> = new Set([
  ...PRE_TRADE_GUARDED_TYPES,
  "REVERSE_ALL",
  "ACTIVATE_DORMANT_GRID",
  "ENABLE_AUTO_STRATEGY",
  "RESUME_TRADE_ZONE",
].filter((type) => type !== "MODIFY_GRID"));

/** The plan-refusable types that count against "maximum entries per day": the ones that place something themselves. */
const PLAN_COUNTED_TYPES: ReadonlySet<string> = new Set(
  [...PLAN_ENTRY_TYPES].filter(
    (type) => type !== "ACTIVATE_DORMANT_GRID" && type !== "ENABLE_AUTO_STRATEGY" && type !== "RESUME_TRADE_ZONE"
  )
);

/**
 * What became of a command the WSS side accepted and handed on for delivery.
 *
 * This exists so the ACK can mean what the app renders it as. The app shows
 * every ACK as "<TYPE> accepted" order feedback, but the ACK used to be sent
 * before delivery was even attempted -- so with the EA disconnected, a trader
 * got a success toast for an order that reached nothing at all.
 */
export interface DeliveryResult {
  delivered: boolean;
  /** Operator-readable explanation, surfaced to the app on the ERROR frame. */
  reason?: string;
}

export type MessageHandler = (type: MessageType, payload: unknown, meta: MessageMeta) => DeliveryResult;

/**
 * Pulls `killSwitch.effective.maxDrawdownPercent` out of a cached EA_CONFIG
 * payload (`WsServer.lastEaConfigByAccount`'s raw, `unknown`-typed value,
 * shaped like `EaConfigPayload` from `../schemas/types`) -- the EA's own
 * LIVE equity kill-switch ceiling for one account.
 *
 * A standalone module-level function rather than a class method so it can
 * be unit-tested directly against a plain JSON fixture, without
 * constructing a real `WsServer` (this codebase deliberately never does
 * that in tests -- see tcpBridge.mockMt5.test.ts's fake harness).
 *
 * Returns undefined on anything missing or non-numeric: no EA_CONFIG cached
 * yet for this account, an EA build old enough to omit the `killSwitch`
 * group, or a malformed cache entry. The caller falls back to the static
 * `config.risk.maxAccountDrawdownPercent` default in that case, exactly as
 * it did before `maxAccountDrawdownPercentOverride` existed.
 */
export function extractLiveMaxDrawdownPercent(cachedEaConfig: unknown): number | undefined {
  const killSwitch = asRecord(asRecord(cachedEaConfig)?.killSwitch);
  const effective = asRecord(killSwitch?.effective);
  const value = effective?.maxDrawdownPercent;
  return typeof value === "number" && Number.isFinite(value) ? value : undefined;
}

/**
 * Trader-readable detail for an INVALID_ENVELOPE/INVALID_PAYLOAD rejection.
 * `errors` are ajv's own instancePath-keyed messages (e.g. "/payload/volume
 * must be >= 0.01") -- genuinely useful for tracking down which field is
 * wrong, so they ride along rather than being discarded, but a plain
 * sentence goes in front rather than handing the trader a bare ajv dump.
 */
function describeValidationFailure(noun: "message" | "command", errors: string[] | undefined): string {
  const detail = `The ${noun} didn't match the expected format`;
  return errors && errors.length > 0 ? `${detail}: ${errors.join("; ")}` : detail;
}

/**
 * Whether a device may add/restart MT5 terminals: only an unrestricted one
 * (no `accounts` claim on its token). Standalone so the rule is unit-
 * testable without a live WsRelayServer -- see handleTerminalManagement.
 */
export function mayManageTerminals(deviceAccounts: ReadonlySet<string> | undefined): boolean {
  return deviceAccounts === undefined;
}

/**
 * Asks the EA-facing side to pull a fresh Market Watch export for
 * `accountId` (every connected terminal when it's undefined). Wired up in
 * relay.ts; see [WsRelayServer.onSymbolRefreshRequest].
 */
export type SymbolRefreshRequester = (accountId: string | undefined) => void;

/**
 * Reports which MT5 terminals are currently connected, so this side can
 * resolve an omitted `accountId` exactly the way relay.ts resolves it for
 * delivery. Wired up in relay.ts; see [WsRelayServer.onConnectedAccounts].
 */
export type ConnectedAccountsProvider = () => string[];

export class WsRelayServer {
  private readonly httpsServer: HttpsServer;
  private readonly wss: WebSocketServer;
  private readonly clients = new Map<WebSocket, ClientState>();
  /**
   * Retention must cover the FULL timestamp-acceptance window, which is
   * `2 * maxSkewMs` wide -- verifySignedEnvelope accepts any envelope whose
   * age falls in [-maxSkewMs, +maxSkewMs], since a client's clock may run
   * either fast or slow.
   *
   * Retaining only `maxSkewMs` left a real replay hole. An envelope stamped
   * T that arrives early (at T - maxSkewMs, from a client running fast) has
   * its nonce evicted at T, while its signature stays valid until
   * T + maxSkewMs -- so the identical signed EXECUTE_ORDER/DEPLOY replays
   * and executes a second time. Retention is tied to the window rather than
   * to the skew so the two can never drift apart again.
   *
   * The extra second is not cosmetic. Both window bounds are inclusive
   * (`age > maxSkewMs` rejects, so `age == maxSkewMs` still passes), and a
   * nonce is cached fractionally later than the timestamp it was checked
   * against. Retaining exactly `2 * maxSkewMs` would expire one tick early
   * at each edge -- a narrower version of the same hole.
   */
  private readonly nonceCache = new NonceCache(config.hmac.maxSkewMs * 2 + 1000);
  /**
   * ACKed envelope `msgId`s (the app's offline-queue idempotency key), keyed
   * per device -- see src/security/idempotencyCache.ts. A retransmission of
   * an already-ACKed command gets the original ACK back and is not executed
   * again.
   */
  private readonly idempotencyCache = new IdempotencyCache(config.idempotency.ttlMs, config.idempotency.maxEntries);
  /**
   * The msgId of the command handleMessage is processing right now, so
   * sendAck/sendError can echo it and sendAck can record it. Set only for
   * the synchronous span of one handleMessage call; an asynchronous reply
   * (terminal provisioning, assistant) lands after it is cleared and goes
   * out without a msgId -- none of those types are queueable in the app.
   */
  private replyContext?: { socket: WebSocket; msgId: string; dedupKey: string };
  private heartbeatTimer?: NodeJS.Timeout;
  private messageHandler?: MessageHandler;
  private symbolRefreshRequester?: SymbolRefreshRequester;
  private connectedAccountsProvider?: ConnectedAccountsProvider;

  /**
   * The EA only sends ACCOUNT_INFO once, right when it connects (and again
   * on its own reconnects) -- not periodically. Without caching it, a
   * client that connects *after* that one-shot broadcast (e.g. the app
   * reconnecting, or a fresh install, while the EA's session is already
   * up) would never see any account data until the EA itself happens to
   * reconnect. Cache the latest snapshot per account_id and replay all of
   * them to every new client instead. Not done for TICK (arrives
   * constantly, no need) or TRADE_UPDATE (a one-off event log -- replaying
   * an old one on connect would misleadingly look like a brand new
   * fill/close).
   */
  private readonly lastAccountInfoByAccount = new Map<string, unknown>();

  /** Balance from the last cached ACCOUNT_INFO per account_id, used by the DEPLOY_STRATEGY_X risk guard and the drawdown guard. */
  private readonly lastBalanceByAccount = new Map<string, number>();

  /**
   * Symbol point/digits/tickValue/tickSize/contractSize from the last
   * cached ACCOUNT_INFO per account_id -- point/digits back the max-
   * slippage guard's pip-size conversion, the rest back the Free Margin
   * Ratio guard's per-level margin estimate (checkGridMarginRequirement).
   */
  private readonly lastSymbolMetaByAccount = new Map<
    string,
    { name?: string; point: number; digits: number; tickValue: number; tickSize: number; contractSize: number }
  >();

  /**
   * Cumulative Exposure & Risk Engine: tickValue/tickSize per (account_id,
   * symbol), unlike [lastSymbolMetaByAccount] above which only ever tracks
   * the EA's own attached chart symbol. Populated from the same ACCOUNT_INFO
   * `symbol` block (keyed by its own name) plus every standalone SYMBOL_INFO
   * broadcast (Multi-Symbol Price Streaming) -- so an open position on a
   * symbol other than the chart one can still get an accurate USD risk
   * figure, as long as the app has asked the EA to watch it at least once.
   */
  private readonly lastSymbolMetaBySymbolByAccount = new Map<string, Map<string, SymbolExposureMeta>>();

  /** Latest TICK (bid/ask for whichever symbol it was reported for) per account_id, used by the max-slippage guard. */
  private readonly lastTickByAccount = new Map<string, { symbol: string; bid: number; ask: number }>();

  /** Latest BASKET_STATUS.totalFloatingPnl per account_id, used by the max-drawdown guard. */
  private readonly lastFloatingPnlByAccount = new Map<string, number>();

  /**
   * Raw `positions` and `pendingOrders` from the last BASKET_STATUS per
   * account_id, used by the MODIFY_GRID risk guard to reconstruct the legs
   * of the grid being edited. Held as the `unknown[]` they arrive as and
   * narrowed at the point of use, same stance the rest of this file takes
   * toward EA-originated payloads.
   *
   * This is the only guard input that comes from the EA's own telemetry
   * rather than from the command being checked, and it has to: MODIFY_GRID
   * names a grid, not a set of legs, so what that grid currently holds is
   * knowable only from the last snapshot it broadcast.
   */
  private readonly lastBasketPositionsByAccount = new Map<string, unknown[]>();
  private readonly lastPendingOrdersByAccount = new Map<string, unknown[]>();

  /**
   * Full latest BASKET_STATUS per account_id, replayed to newly connecting
   * clients same as ACCOUNT_INFO/EMERGENCY_HALT.
   *
   * Unlike TICK, this is current state, not a stream of events, and the EA
   * sends exactly one empty-basket frame on the open-to-flat transition
   * (BridgeEA.mq5's g_basketWasEmpty latch) rather than repeating it -- so a
   * client that missed that one frame (mid-reconnect, a dropped socket
   * write) had no way to ever learn positions were closed short of a brand
   * new position reopening the periodic cadence. Without this replay, the
   * dashboard's positions list -- driven entirely by BASKET_STATUS, see
   * dashboard_notifier.dart -- is exactly the state that goes stale after a
   * close and survives a client reconnect, since nothing else resyncs it.
   */
  private readonly lastBasketStatusByAccount = new Map<string, unknown>();

  /** Latest ACCOUNT_INFO.marginFree per account_id, used by the Free Margin Ratio guard. */
  private readonly lastFreeMarginByAccount = new Map<string, number>();

  /** Latest ACCOUNT_INFO.leverage per account_id, used by the Free Margin Ratio guard. */
  private readonly lastLeverageByAccount = new Map<string, number>();
  /**
   * Half/Full grids this bridge forwarded, per account then deployId, so a
   * later MODIFY_GRID on one is measured against its own 50/100% rather than
   * the bridge-wide grid cap. In memory only: after a bridge restart a tiered
   * grid's stop can still be tightened (a risk-reducing modify always passes
   * checkGridModifyRisk), but widening it past the bridge-wide cap is refused
   * -- the safe direction to forget in.
   */
  private readonly gridRiskTierByAccount = new Map<string, Map<string, number>>();

  /** Latest EMERGENCY_HALT payload per account_id, replayed to newly connecting clients same as ACCOUNT_INFO. */
  private readonly lastEmergencyHaltByAccount = new Map<string, unknown>();

  /**
   * Latest AUTO_STRATEGY_STATUS per account_id (Dashboard Auto-Strategy
   * toggle), replayed to newly connecting clients same as
   * ACCOUNT_INFO/EMERGENCY_HALT so the Dashboard's toggle reflects the EA's
   * confirmed state immediately, not just after the next OnTimer tick.
   */
  private readonly lastAutoStrategyStatusByAccount = new Map<string, AutoStrategyStatusPayload>();

  /**
   * Latest STRATEGY_DEPLOYS_STATUS per account_id (standing Strategy N/S
   * deploys). Current state, not an event, so it is replayed to newly
   * connecting clients same as AUTO_STRATEGY_STATUS -- the app's Stop
   * controls must be correct immediately, not after the next status tick.
   */
  private readonly lastStrategyDeploysStatusByAccount = new Map<string, StrategyDeploysStatusPayload>();
  /**
   * Latest TRADE_ZONES_STATUS per account. Cached and replayed like the
   * deploys status, and its presence doubles as the "this EA supports Zones"
   * capability (an older EA never sends one).
   */
  private readonly lastTradeZonesStatusByAccount = new Map<string, TradeZonesStatusPayload>();
  /**
   * The previous zone states, for edge detection (alert on approach / fill,
   * plan entry on reentry). Deliberately NOT cleared when a terminal
   * disconnects, so a reconnect that re-sends every state is not news.
   */
  private readonly previousTradeZonesByAccount = new Map<string, Map<string, TradeZoneStatusEntry>>();

  /**
   * Latest EA_CONFIG per account_id (Settings tab's EA Tuning section),
   * replayed to newly connecting clients same as ACCOUNT_INFO/EMERGENCY_HALT.
   *
   * The app must never guess what tuning the EA is running, and without a
   * replay it would show "waiting for the EA" until the next SET_EA_CONFIG
   * -- the EA only sends this on its own connect handshake and after an
   * accepted write, not on a timer. Cleared when a terminal disconnects (see
   * relay.ts): a terminal that reconnects after a restart has reverted to its
   * compiled inputs, so a pre-restart frame would be actively wrong.
   */
  private readonly lastEaConfigByAccount = new Map<string, unknown>();

  /**
   * Latest MARKET_REGIME per account_id (Phase 13), replayed to newly
   * connecting clients same as ACCOUNT_INFO/EMERGENCY_HALT so the Smart
   * Analysis Panel isn't blank until the next candle close, and consulted
   * by the DEPLOY_STRATEGY_X handler below via checkMarketRegimeForGrid.
   */
  private readonly lastMarketRegimeByAccount = new Map<string, MarketRegimePayload>();

  /**
   * Latest *periodic* MTF_STRUCTURE per account_id (Multi-Timeframe Structure
   * & POI Engine), replayed to newly connecting clients same as
   * ACCOUNT_INFO/MARKET_REGIME so the Structure Map screen isn't blank until
   * the EA's next scheduled broadcast.
   *
   * Two things this cache is deliberately NOT:
   *
   *   - It is not consulted by any guard. Unlike lastMarketRegimeByAccount,
   *     which checkMarketRegimeForGrid gates DEPLOY_STRATEGY_X on, nothing
   *     reads this to allow or block a trade. Keep it that way.
   *   - It does not hold on-demand runs. A REQUEST_STRUCTURE_ANALYSIS answer
   *     (`onDemand: true`) is one trader inspecting one preset; caching it
   *     would make every newly connecting client replay that instead of the
   *     account's default reading. Those frames are relayed, never stored.
   */
  private readonly lastMtfStructureByAccount = new Map<string, MtfStructurePayload>();

  /**
   * AI Assistant (Q_ASSISTANT). `null` when unconfigured (no
   * ASSISTANT_LLM_API_KEY) -- built once at construction, not per-request,
   * since a provider adapter holds nothing account-specific.
   */
  private readonly assistantProvider = createAssistantProvider();

  /**
   * Per-connection Q_ASSISTANT timestamps, trimmed to the trailing 60s on
   * every check. An LLM call has real per-request cost, unlike everything
   * else this bridge relays -- see config.assistant.maxRequestsPerMinutePerConnection.
   * Deliberately per-clientId, not global: one chatty device must not lock
   * out every other paired device.
   */
  private readonly assistantRequestTimestampsByClient = new Map<string, number[]>();

  /**
   * News feed (GET_NEWS). `null` when unconfigured (no NEWS_PROVIDER) --
   * same posture as assistantProvider above. When non-null, `start()`/
   * `stop()` below also drive a background NewsPoller that keeps
   * news/newsCache.ts's single process-wide snapshot warm; GET_NEWS itself
   * only ever reads that cache, never calls the provider directly.
   */
  private readonly newsProvider = createNewsProvider();
  private readonly newsPoller = this.newsProvider ? new NewsPoller(this.newsProvider) : undefined;

  /**
   * Per-connection GET_NEWS timestamps, same sliding-60s-window shape as
   * assistantRequestTimestampsByClient but counted separately -- see
   * config.news.maxRequestsPerMinutePerConnection.
   */
  private readonly newsRequestTimestampsByClient = new Map<string, number[]>();

  /**
   * Latest MARKET_WATCH_SYMBOLS per account_id (Dynamic Symbol
   * Synchronization). Replayed to newly connecting clients like
   * ACCOUNT_INFO so the app's symbol picker is populated the instant it
   * opens, rather than only after the EA next reconnects -- the EA exports
   * this once per connect, not periodically. The symbol *names* themselves
   * additionally live in the shared symbolCatalog (utils/symbolMapper.ts),
   * which is what resolves canonical ids onto this broker's spelling when a
   * command is delivered.
   */
  private readonly lastMarketWatchByAccount = new Map<string, MarketWatchSymbolsPayload>();

  /**
   * Terminal provisioning (ADD_ACCOUNT / RESTART_TERMINAL /
   * LIST_MANAGED_TERMINALS). Undefined until index.ts attaches one; until
   * then ADD/RESTART answer PROVISIONING_UNAVAILABLE and LIST answers
   * `available: false`.
   */
  private terminalProvisioner?: TerminalProvisioner;

  /**
   * Bridge-side alert rules (SYNC_ALERT_RULES). Undefined until index.ts
   * attaches one; until then a sync answers ALERTS_UNAVAILABLE.
   */
  private alertRules?: AlertRuleStore;

  /**
   * Per-connection ADD_ACCOUNT + RESTART_TERMINAL timestamps, same sliding
   * window as the assistant/news limits -- see
   * config.terminals.maxRequestsPerMinutePerConnection.
   */
  private readonly terminalRequestTimestampsByClient = new Map<string, number[]>();

  /** Rolling 24h realized-loss ledger backing the daily-loss cap guard (see checkDailyLossLimit). */
  private readonly dailyLossTracker = new DailyRealizedLossTracker();
  private readonly dailyLossSeeded = new Set<string>();

  /** vps_bridge's one durable log -- see persistence/tradeJournal.ts's header comment. */
  private readonly tradeJournal = new TradeJournal();

  /**
   * Balance/equity history (persistence/equityJournal.ts). Undefined until
   * index.ts attaches one -- the same shape as [alertRules] -- so a server
   * built without it (every routing test) records nothing and writes no
   * files, and GET_EQUITY_HISTORY answers with an empty history.
   */
  private equityJournal: EquityJournal | undefined;

  /**
   * The trader's own rules per account (plan/tradingPlanStore.ts).
   * Undefined until index.ts attaches one, like [equityJournal]: a server
   * built without it enforces no plan and answers SET_TRADING_PLAN with
   * PLAN_UNAVAILABLE.
   */
  private tradingPlan: TradingPlanStore | undefined;

  /** Per-connection GET_EQUITY_HISTORY timestamps -- see EQUITY_HISTORY_MAX_REQUESTS_PER_MINUTE. */
  private readonly equityHistoryRequestTimestampsByClient = new Map<string, number[]>();

  /** High-Frequency Risk Guard: per-account consecutive-loss tracker for STRATEGY_Z_VWAP (see risk/zVwapRiskGuard.ts). */
  private readonly zVwapLossGuard = new ZVwapConsecutiveLossGuard();

  /** Loads the last 24h of journaled losses for an account the first time it is touched after a restart. */
  private seedDailyLoss(accountId: string): void {
    if (this.dailyLossSeeded.has(accountId)) return;
    this.dailyLossSeeded.add(accountId);
    const since = Date.now() - 24 * 60 * 60 * 1000;
    const losses = this.tradeJournal
      .read(accountId, { since, limit: TRADE_HISTORY_MAX_LIMIT })
      .filter((e) => e.status === "CLOSED" && (e.netRealizedPnl ?? 0) < 0)
      .map((e) => ({ lossAmount: -(e.netRealizedPnl as number), atMs: e.timestamp }));
    this.dailyLossTracker.seed(accountId, losses);
  }

  private realizedLoss24h(accountId: string): number {
    this.seedDailyLoss(accountId);
    return this.dailyLossTracker.getRealizedLossLast24h(accountId);
  }

  constructor() {
    this.httpsServer = createHttpsServer({
      cert: readFileSync(config.wss.tlsCertPath),
      key: readFileSync(config.wss.tlsKeyPath),
      minVersion: config.wss.tlsMinVersion,
    });

    this.wss = new WebSocketServer({
      server: this.httpsServer,
      // Every legitimate frame is a small JSON command; the ws default cap is
      // 100 MiB, which would let one client exhaust memory.
      maxPayload: 1024 * 1024,
      // Phase 8: JWT bearer-token auth gates the handshake itself, before
      // the WS upgrade completes -- a missing/invalid/expired token gets a
      // real HTTP 401, the socket never opens. Per-message HMAC signing
      // (verifySignedEnvelope below) still runs unconditionally on every
      // message after that; this only answers "is this a paired device".
      verifyClient: (info, callback) => {
        const header = info.req.headers.authorization;
        const token = header?.startsWith("Bearer ") ? header.slice("Bearer ".length) : undefined;
        const result = verifyAccessToken(token, config.auth.jwtSecret, config.auth.issuer, config.auth.audience);
        if (!result.valid) {
          logger.warn("Rejected WSS handshake: JWT auth failed", { reason: result.reason });
          callback(false, 401, "Unauthorized");
          return;
        }
        (info.req as AuthenticatedRequest).deviceId = result.claims!.sub;
        (info.req as AuthenticatedRequest).deviceAccounts = result.claims!.accounts;
        callback(true);
      },
    });
    this.wss.on("connection", (socket, request) => this.handleConnection(socket, request as AuthenticatedRequest));
    this.wss.on("error", (err) => logger.error("WebSocketServer error", { error: err.message }));
  }

  onMessage(handler: MessageHandler): void {
    this.messageHandler = handler;
  }

  /**
   * Registers how to ask an EA for a fresh Market Watch export. Called only
   * when a GET_AVAILABLE_SYMBOLS lands on an account with nothing cached --
   * the answer to *this* request still goes back immediately as an unsynced
   * AVAILABLE_SYMBOLS; the export the EA sends in response arrives later as
   * an ordinary MARKET_WATCH_SYMBOLS broadcast.
   */
  onSymbolRefreshRequest(handler: SymbolRefreshRequester): void {
    this.symbolRefreshRequester = handler;
  }

  /**
   * Registers how to list the currently connected terminals, so an omitted
   * `accountId` can be resolved to the same terminal relay.ts will actually
   * deliver to -- see [resolveGuardAccountId].
   */
  onConnectedAccounts(provider: ConnectedAccountsProvider): void {
    this.connectedAccountsProvider = provider;
  }

  /**
   * Hooks up terminal provisioning, and pushes its TERMINAL_STATUS changes
   * to every unrestricted device -- the same audience allowed to send the
   * commands that cause them (see handleTerminalManagement).
   */
  attachTerminalProvisioner(provisioner: TerminalProvisioner): void {
    this.terminalProvisioner = provisioner;
    provisioner.onStatus((status) => {
      const message = JSON.stringify({ type: "TERMINAL_STATUS", payload: status, timestamp: Date.now() });
      for (const [socket, state] of this.clients) {
        if (socket.readyState !== WebSocket.OPEN || !mayManageTerminals(state.accounts)) continue;
        socket.send(message);
      }
    });
  }

  attachAlertRuleStore(store: AlertRuleStore): void {
    this.alertRules = store;
  }

  attachEquityJournal(journal: EquityJournal): void {
    this.equityJournal = journal;
  }

  /**
   * Every change in an account's plan state -- a new plan, a lock starting
   * or ending, the day rolling over, a counter moving -- goes straight to
   * the devices entitled to see that account.
   */
  attachTradingPlanStore(store: TradingPlanStore): void {
    this.tradingPlan = store;
    store.onStateChanged((state) => this.pushTradingPlanState(state));
  }

  private pushTradingPlanState(state: TradingPlanStatePayload): void {
    this.sendToEntitledClients(
      state.accountId,
      JSON.stringify({ type: "TRADING_PLAN_STATE", accountId: state.accountId, payload: state, timestamp: Date.now() })
    );
  }

  /**
   * Pushes a fired alert rule to every unrestricted device -- the same
   * audience allowed to sync rules (see handleSyncAlertRules). Live only:
   * never cached for replay, see AlertFiredPayload.
   */
  broadcastAlertFired(fired: FiredAlert): void {
    const payload: AlertFiredPayload = {
      ruleId: fired.rule.id,
      symbol: fired.rule.symbol,
      message: fired.message,
      firedAt: fired.firedAt,
      disabled: fired.disabled,
    };
    const message = JSON.stringify({ type: "ALERT_FIRED", accountId: fired.accountId, payload, timestamp: Date.now() });
    for (const [socket, state] of this.clients) {
      if (socket.readyState !== WebSocket.OPEN || !mayManageTerminals(state.accounts)) continue;
      socket.send(message);
    }
  }

  /**
   * The account a command is really about, for the purpose of reading its
   * cached balance/tick/regime in the pre-trade guards below.
   *
   * relay.ts already routes a command with no `accountId` to the single
   * connected terminal (resolveImplicitAccountId), because single-account
   * setups have no reason to name one. The guards did NOT mirror that: they
   * read `accountId ? cache.get(accountId) : undefined` and every guard
   * fails open on undefined. So an unaddressed command was delivered and
   * executed with the drawdown, daily-loss, slippage, grid-risk and margin
   * checks all silently skipped.
   *
   * That is reachable in normal use, not just in exotic setups: the app's
   * `selectedAccountId` stays null until the first ACCOUNT_INFO lands, and
   * the Execution tab is usable before then.
   *
   * Resolution deliberately matches relay.ts's rule exactly -- exactly one
   * terminal, or nothing. Guarding a different account than the one about to
   * receive the order would be worse than not guarding at all, so this
   * refuses to guess whenever delivery would also refuse to.
   */
  private resolveGuardAccountId(explicit: string | undefined): string | undefined {
    if (explicit !== undefined) return explicit;
    const ids = this.connectedAccountsProvider?.() ?? [];
    return ids.length === 1 ? ids[0] : undefined;
  }

  /**
   * Drops the cached EA_CONFIG for one account, called when its terminal
   * disconnects.
   *
   * Runtime tuning overrides live in the EA's RAM and do not survive a
   * restart or recompile -- the EA reverts to MT5's Inputs dialog. Replaying
   * a pre-restart frame to a newly connecting app would therefore show
   * overrides that are no longer in force, which is worse than showing
   * nothing: the app would report a stop distance or abort limit the EA is
   * not actually using.
   */
  clearEaConfig(accountId: string): void {
    this.lastEaConfigByAccount.delete(accountId);
  }

  /**
   * Drops the frames replayed to newly connecting apps for one account,
   * called when its terminal disconnects.
   *
   * These used to outlive the terminal forever, so an app opened an hour
   * after an EA went away still saw that account as live -- with a stale
   * balance, stale positions, and (worse) as a valid copy-trade target. A
   * terminal that reconnects re-sends every one of these on its own
   * (ACCOUNT_INFO within a second, BASKET_STATUS on its next sweep), so
   * nothing is lost by forgetting them.
   *
   * The EMERGENCY_HALT frame is deliberately KEPT: the lockout banner must
   * survive a flapping link, and the kill-switch's latch lives in the EA,
   * not in this cache. The guard-side telemetry (balance, tick, margin) is
   * kept too -- it is only read for an account a command names, and a
   * command to a disconnected terminal is refused at delivery anyway.
   */
  clearAccountReplayCaches(accountId: string): void {
    this.lastAccountInfoByAccount.delete(accountId);
    this.lastBasketStatusByAccount.delete(accountId);
    this.lastAutoStrategyStatusByAccount.delete(accountId);
    this.lastStrategyDeploysStatusByAccount.delete(accountId);
    this.lastTradeZonesStatusByAccount.delete(accountId);
    this.lastMarketRegimeByAccount.delete(accountId);
    this.lastMtfStructureByAccount.delete(accountId);
  }

  /**
   * DELETE_TERMINAL: forget everything cached for the account, including the
   * guard telemetry clearAccountReplayCaches keeps. A deleted account has no
   * terminal to reconnect, so none of it can be refreshed or used again.
   * Keys are account ids, which can be `login:label`, so match by login.
   */
  purgeAccountState(login: string): void {
    const maps: Map<string, unknown>[] = [
      this.lastAccountInfoByAccount,
      this.lastBalanceByAccount,
      this.lastSymbolMetaByAccount,
      this.lastSymbolMetaBySymbolByAccount,
      this.lastTickByAccount,
      this.lastFloatingPnlByAccount,
      this.lastBasketPositionsByAccount,
      this.lastPendingOrdersByAccount,
      this.lastBasketStatusByAccount,
      this.lastFreeMarginByAccount,
      this.lastLeverageByAccount,
      this.lastEmergencyHaltByAccount,
      this.lastAutoStrategyStatusByAccount,
      this.lastStrategyDeploysStatusByAccount,
      this.lastTradeZonesStatusByAccount,
      this.previousTradeZonesByAccount,
      this.lastEaConfigByAccount,
      this.lastMarketRegimeByAccount,
      this.lastMtfStructureByAccount,
      this.lastMarketWatchByAccount,
    ];
    for (const map of maps) {
      for (const key of [...map.keys()]) {
        if (key === login || key.startsWith(`${login}:`)) map.delete(key);
      }
    }
  }

  start(): void {
    this.httpsServer.listen(config.wss.port, () => {
      logger.info("WSS server listening", { port: config.wss.port });
    });
    this.startHeartbeat();
    // Never starts at all when newsProvider is null (unconfigured) -- see
    // news/newsPoller.ts's doc comment.
    this.newsPoller?.start();
  }

  stop(): void {
    if (this.heartbeatTimer) clearInterval(this.heartbeatTimer);
    this.newsPoller?.stop();
    for (const socket of this.clients.keys()) socket.terminate();
    this.clients.clear();
    this.wss.close();
    this.httpsServer.close();
  }

  /**
   * Push a message down to every connected Android client (e.g.
   * TRADE_UPDATE/ACCOUNT_INFO/TICK/BASKET_STATUS relayed from an EA).
   * `accountId` tags which terminal the broadcast originated from so
   * multi-account clients can filter/route it to the right account's UI.
   */
  broadcast(type: MessageType, payload: unknown, accountId: string): void {
    /**
     * What actually goes on the wire to the app. Identical to `payload` for
     * every type except MARKET_WATCH_SYMBOLS, whose EA-side form is a bare
     * list of broker names -- the bridge enriches it with each name's
     * canonical id below so the app never has to reimplement
     * utils/symbolMapper.ts's normalization rules in Dart.
     */
    let outboundPayload = payload;

    if (type === "ACCOUNT_INFO") {
      this.lastAccountInfoByAccount.set(accountId, payload);
      const info = payload as Partial<AccountInfoPayload> | undefined;
      if (typeof info?.balance === "number") this.lastBalanceByAccount.set(accountId, info.balance);
      if (typeof info?.marginFree === "number") this.lastFreeMarginByAccount.set(accountId, info.marginFree);
      if (typeof info?.leverage === "number") this.lastLeverageByAccount.set(accountId, info.leverage);
      // Equity history: every reading goes to the journal, which keeps one
      // sample per interval. Synchronous and in-memory here; the journal
      // does its disk writes off this path.
      if (typeof info?.balance === "number" && typeof info.equity === "number") {
        this.equityJournal?.observe(accountId, info.balance, info.equity);
        // Trading plan: the loss and profit locks are judged on every
        // reading and latched, so they do not depend on an order arriving.
        this.tradingPlan?.observe(accountId, info.balance, info.equity);
      }
      const symbol = info?.symbol;
      if (
        symbol &&
        typeof symbol.point === "number" &&
        typeof symbol.digits === "number" &&
        typeof symbol.tickValue === "number" &&
        typeof symbol.tickSize === "number" &&
        typeof symbol.contractSize === "number"
      ) {
        this.lastSymbolMetaByAccount.set(accountId, {
          name: typeof symbol.name === "string" ? symbol.name : undefined,
          point: symbol.point,
          digits: symbol.digits,
          tickValue: symbol.tickValue,
          tickSize: symbol.tickSize,
          contractSize: symbol.contractSize,
        });
        if (typeof symbol.name === "string" && symbol.name.length > 0) {
          this.setSymbolExposureMeta(accountId, symbol.name, symbol.tickValue, symbol.tickSize);
        }
      }
    } else if ((type as string) === "SYMBOL_INFO") {
      // Multi-Symbol Price Streaming: same EA-originated-only caveat as
      // TICK/BASKET_STATUS below. Feeds the Cumulative Exposure & Risk
      // Engine's per-symbol tick meta cache for any symbol beyond the chart
      // one -- see [lastSymbolMetaBySymbolByAccount]'s doc comment.
      const info = payload as Partial<SymbolInfoPayload> | undefined;
      if (
        typeof info?.name === "string" &&
        info.name.length > 0 &&
        typeof info.tickValue === "number" &&
        typeof info.tickSize === "number"
      ) {
        this.setSymbolExposureMeta(accountId, info.name, info.tickValue, info.tickSize);
      }
    } else if ((type as string) === "TICK") {
      // TICK is EA-originated only (never sent by the app), so it isn't a
      // member of the app-facing MessageType union -- see TickPayload's doc
      // comment in schemas/types.ts.
      const tick = payload as Partial<TickPayload> | undefined;
      if (typeof tick?.symbol === "string" && typeof tick.bid === "number" && typeof tick.ask === "number") {
        this.lastTickByAccount.set(accountId, { symbol: tick.symbol, bid: tick.bid, ask: tick.ask });
      }
    } else if ((type as string) === "BASKET_STATUS") {
      // Same EA-originated-only caveat as TICK above.
      const status = payload as Partial<BasketStatusPayload> | undefined;
      // Cached whole, unconditionally (including the empty-basket frame),
      // so a newly connecting client can be replayed the account's current
      // positions/pending state immediately -- see the field's own doc
      // comment for why that replay matters.
      this.lastBasketStatusByAccount.set(accountId, payload);
      // totalFloatingPnl, NOT basketScopeFloatingPnl. The EA sends both, and
      // they differ once the trader widens the Basket Command Scope to include
      // hand-opened trades. The guard must keep measuring only what the EA
      // opened: folding a manual loss in here would start refusing the
      // trader's own new orders citing a drawdown they never asked this guard
      // to police. Widening the guard is a risk-policy decision of its own.
      if (typeof status?.totalFloatingPnl === "number") {
        this.lastFloatingPnlByAccount.set(accountId, status.totalFloatingPnl);
      }
      // Cumulative Exposure & Risk Engine: every BASKET_STATUS relay is a
      // full snapshot of this account's open positions AND working orders,
      // so it's both the natural trigger to recompute and push a fresh
      // SYMBOL_EXPOSURE right behind it (see [broadcastSymbolExposure]) and
      // the only source for what a grid currently holds, which the
      // MODIFY_GRID risk guard needs.
      const hasPositions = Array.isArray(status?.positions);
      // `pendingOrders` is absent entirely when talking to an EA build older
      // than this field -- treated as "no working orders", never an error.
      const hasPendingOrders = Array.isArray(status?.pendingOrders);
      if (hasPositions || hasPendingOrders) {
        const positions = hasPositions ? (status?.positions as unknown[]) : [];
        const pendingOrders = hasPendingOrders ? (status?.pendingOrders as unknown[]) : [];
        this.lastBasketPositionsByAccount.set(accountId, positions);
        this.lastPendingOrdersByAccount.set(accountId, pendingOrders);
        this.broadcastSymbolExposure(accountId, positions, pendingOrders);
        // Trading plan: a position opened by hand in MT5 never passes the
        // guards, so the plan can only notice it here. Skipped when the EA
        // capped the list -- a ticket missing from a truncated frame would
        // look new the next time it appeared.
        if (hasPositions && status?.unmanagedTruncated !== true) this.noteHandOpenedPositions(accountId, positions);
      }
    } else if (type === "TRADE_UPDATE") {
      // Feeds the rolling 24h daily-loss cap guard: a CLOSED fill's net
      // realized P&L (profit + commission + swap, same accounting the EA's
      // ComputeBasketFloatingProfit uses) is the only thing this tracker
      // cares about -- FILLED/PARTIAL/REJECTED/MODIFIED updates carry no
      // final realized figure yet.
      const update = payload as Partial<TradeUpdatePayload> | undefined;
      if (update?.status === "CLOSED") {
        const netProfit = netRealizedPnlOf(update);
        this.seedDailyLoss(accountId);
        this.dailyLossTracker.recordRealizedPnl(accountId, netProfit);
        // High-Frequency Risk Guard: a no-op for any orderId that isn't a
        // registered STRATEGY_Z_VWAP deploy (see zVwapLossGuard.registerDeploy).
        if (update.orderId) this.zVwapLossGuard.recordTradeClosed(update.orderId, netProfit, accountId);
        // Trading plan: feeds the pause-after-losses rule.
        if (update.orderId) this.tradingPlan?.noteClose(accountId, update.orderId, netProfit);
      }
      // Trade journal (persistence/tradeJournal.ts): records both halves of
      // a round-trip, unlike the daily-loss tracker above which only cares
      // about realized losses on CLOSED. TradeUpdatePayload carries no
      // `symbol` -- resolved from the last cached BASKET_STATUS positions
      // snapshot instead (same asRecord narrowing broadcastSymbolExposure
      // already uses on that array).
      if (update?.ticket !== undefined && (update.status === "FILLED" || update.status === "CLOSED")) {
        const netRealizedPnl =
          update.status === "CLOSED" ? netRealizedPnlOf(update) : undefined;
        const entry: TradeJournalEntry = {
          accountId,
          ticket: update.ticket,
          orderId: update.orderId ?? "",
          symbol: this.resolveSymbolForTicket(accountId, update.ticket),
          status: update.status,
          price: update.price,
          volume: update.volume,
          profit: update.profit,
          commission: update.commission,
          swap: update.swap,
          netRealizedPnl,
          timestamp: update.timestamp ?? Date.now(),
          tranche: update.tranche,
        };
        this.tradeJournal.record(accountId, entry);
      }
    } else if ((type as string) === "EMERGENCY_HALT") {
      // Phase RISK: the EA's local hard equity kill-switch tripped. Cached
      // and replayed to new clients same as ACCOUNT_INFO -- see
      // EmergencyHaltPayload's doc comment in schemas/types.ts.
      this.lastEmergencyHaltByAccount.set(accountId, payload);
      // Critical-event notifier (notifications/criticalEventNotifier.ts):
      // the one event worth paging the trader for even if the app is
      // closed. Fire-and-forget -- a notification failure must never affect
      // the halt itself, which has already happened on the EA side.
      {
        const halt = payload as Partial<EmergencyHaltPayload> | undefined;
        void criticalEventNotifier.notify({
          kind: "EMERGENCY_HALT",
          accountId,
          message: buildEmergencyHaltMessage(accountId, halt?.equity ?? 0, halt?.drawdownPercent ?? 0),
        });
      }
    } else if ((type as string) === "SAFETY_LOCKOUT_CLEARED") {
      // The EA confirming it unlatched its equity kill-switch, in response
      // to a RESET_SAFETY_LOCKOUT. Dropping the cached halt here is the
      // whole point: without it, handleConnection would keep replaying the
      // stale EMERGENCY_HALT to every newly connecting client and the app's
      // Safety Lockout banner would come straight back on reconnect.
      //
      // The message itself still falls through to the broadcast below --
      // that is what tells already-connected apps to clear the banner. They
      // deliberately do not clear it optimistically on send, so a reset that
      // never reached a disconnected EA leaves the banner up.
      this.lastEmergencyHaltByAccount.delete(accountId);
      logger.info("Safety lockout cleared by EA; dropped cached EMERGENCY_HALT", { accountId });
    } else if ((type as string) === "MARKET_REGIME") {
      // Phase 13: same EA-originated-only caveat as TICK/BASKET_STATUS
      // above. Cached for checkMarketRegimeForGrid and replayed to new
      // clients same as ACCOUNT_INFO/EMERGENCY_HALT.
      const regime = payload as Partial<MarketRegimePayload> | undefined;
      if (
        typeof regime?.symbol === "string" &&
        (regime.regime === "RANGING" || regime.regime === "TRENDING") &&
        typeof regime.adx === "number" &&
        typeof regime.atr === "number" &&
        typeof regime.smaSlopePips === "number" &&
        typeof regime.timestamp === "number"
      ) {
        this.lastMarketRegimeByAccount.set(accountId, regime as MarketRegimePayload);
      }
    } else if ((type as string) === "MTF_STRUCTURE") {
      // Multi-Timeframe Structure & POI Engine: same EA-originated-only
      // caveat as TICK/BASKET_STATUS/MARKET_REGIME above. Narrowed
      // defensively rather than trusted, then cached only when it is the
      // EA's own periodic reading -- see lastMtfStructureByAccount.
      const structure = this.narrowMtfStructure(payload);
      if (!structure) {
        logger.warn("Dropped unusable MTF_STRUCTURE frame from EA (not cached)", { accountId });
      } else if (!structure.onDemand) {
        this.lastMtfStructureByAccount.set(accountId, structure);
      }
    } else if ((type as string) === "AUTO_STRATEGY_STATUS") {
      // Dashboard Auto-Strategy toggle: EA-originated only, same
      // EA-broadcast-only caveat as TICK/BASKET_STATUS/MARKET_REGIME above.
      // Cached and replayed to new clients same as
      // ACCOUNT_INFO/EMERGENCY_HALT/MARKET_REGIME.
      const status = payload as Partial<AutoStrategyStatusPayload> | undefined;
      if (typeof status?.active === "boolean" && typeof status.timestamp === "number") {
        this.lastAutoStrategyStatusByAccount.set(accountId, status as AutoStrategyStatusPayload);
      }
    } else if ((type as string) === "STRATEGY_DEPLOYS_STATUS") {
      // Standing Strategy N/S deploys: EA-originated only, same
      // EA-broadcast-only caveat as AUTO_STRATEGY_STATUS above. Narrowed
      // just enough to be safe to replay.
      const status = payload as Partial<StrategyDeploysStatusPayload> | undefined;
      if (Array.isArray(status?.deploys) && typeof status.timestamp === "number") {
        this.lastStrategyDeploysStatusByAccount.set(accountId, status as StrategyDeploysStatusPayload);
      }
    } else if ((type as string) === "TRADE_ZONES_STATUS") {
      // Zones: EA-originated only, same caveat as STRATEGY_DEPLOYS_STATUS.
      // Cached (replayed to new clients, and the capability marker), then
      // diffed against the previous frame for the optional alert and for the
      // trading plan's entry count on each reentry.
      const status = narrowTradeZonesStatus(payload);
      if (status) {
        this.lastTradeZonesStatusByAccount.set(accountId, status);
        this.noteTradeZoneEdges(accountId, status);
      }
    } else if ((type as string) === "EA_CONFIG") {
      // EA Tuning: EA-originated only, same EA-broadcast-only caveat as
      // TICK/BASKET_STATUS/MARKET_REGIME above. Not schema-validated (no
      // MessageType entry), same as RESCUE_STATUS/BASKET_STATUS.
      if (payload && typeof payload === "object") {
        this.lastEaConfigByAccount.set(accountId, payload);
      }
    } else if ((type as string) === "MARKET_WATCH_SYMBOLS") {
      // Dynamic Symbol Synchronization: same EA-originated-only caveat as
      // TICK/BASKET_STATUS/MARKET_REGIME above. Feeds the shared
      // symbolCatalog (which relay.ts resolves outbound command symbols
      // against) as well as this replay cache.
      const watch = payload as Partial<MarketWatchSymbolsPayload> | undefined;
      if (Array.isArray(watch?.symbols)) {
        const normalized: MarketWatchSymbolsPayload = {
          symbols: watch.symbols.filter((s): s is string => typeof s === "string"),
          count: typeof watch.count === "number" ? watch.count : watch.symbols.length,
          total: typeof watch.total === "number" ? watch.total : watch.symbols.length,
          truncated: watch.truncated === true,
          timestamp: typeof watch.timestamp === "number" ? watch.timestamp : Date.now(),
        };
        this.lastMarketWatchByAccount.set(accountId, normalized);
        symbolCatalog.setSymbols(accountId, normalized.symbols);
        outboundPayload = this.enrichMarketWatch(accountId, normalized);
      }
    }
    const message = JSON.stringify({ type, accountId, payload: outboundPayload, timestamp: Date.now() });
    this.sendToEntitledClients(accountId, message);
  }

  /**
   * Whether this connection's device is entitled to see `accountId`.
   *
   * Unrestricted (no `accounts` claim) is the default and covers the
   * single-trader deployment this system is built around -- the behaviour is
   * then identical to before scoping existed. A device whose token names
   * specific accounts sees only those: without this, every paired device
   * received every account's balance, positions and P&L, because broadcasts
   * are tagged with an accountId for the client to filter on rather than
   * being filtered here.
   */
  private clientMaySeeAccount(socket: WebSocket, accountId: string): boolean {
    const scope = this.clients.get(socket)?.accounts;
    return scope === undefined || scope.has(accountId);
  }

  /**
   * Whether this connection may issue the command it just sent, given its
   * device's account scope.
   *
   * An unrestricted device (no `accounts` claim -- the single-trader
   * default) passes everything, so this is a no-op for existing
   * deployments. For a scoped device:
   *   - a command naming an accountId must name one in scope;
   *   - a Trade Copier broadcast is refused outright, since it fans out to
   *     every connected terminal by definition and cannot be narrowed;
   *   - an unaddressed command is allowed only when the terminal it would
   *     implicitly route to (see resolveGuardAccountId) is in scope --
   *     otherwise omitting accountId would be a trivial way around the whole
   *     check.
   */
  private checkAccountScope(
    socket: WebSocket,
    accountId: string | undefined,
    broadcast: boolean
  ): { allowed: boolean; reason?: string } {
    const scope = this.clients.get(socket)?.accounts;
    if (scope === undefined) return { allowed: true };

    if (broadcast) {
      return {
        allowed: false,
        reason: "This device is scoped to specific accounts and may not send Trade Copier broadcasts",
      };
    }

    const target = this.resolveGuardAccountId(accountId);
    if (target === undefined) {
      return {
        allowed: false,
        reason: "This device is scoped to specific accounts, so the command must name the accountId it targets",
      };
    }
    if (!scope.has(target)) {
      return { allowed: false, reason: `This device is not authorized for account ${target}` };
    }
    return { allowed: true };
  }

  /** Sends one already-serialized frame to every client entitled to see `accountId`. */
  private sendToEntitledClients(accountId: string, message: string): void {
    for (const socket of this.clients.keys()) {
      if (socket.readyState !== WebSocket.OPEN) continue;
      if (!this.clientMaySeeAccount(socket, accountId)) continue;
      socket.send(message);
    }
  }

  private setSymbolExposureMeta(accountId: string, symbol: string, tickValue: number, tickSize: number): void {
    let bySymbol = this.lastSymbolMetaBySymbolByAccount.get(accountId);
    if (!bySymbol) {
      bySymbol = new Map();
      this.lastSymbolMetaBySymbolByAccount.set(accountId, bySymbol);
    }
    bySymbol.set(symbol, { tickValue, tickSize });
  }

  /**
   * Cumulative Exposure & Risk Engine: computes each open symbol's
   * open_lots/pending_lots/active_risk_usd (analysis/symbolExposure.ts) from
   * a just-relayed BASKET_STATUS's raw `positions` and pushes it straight to
   * every connected client as its own SYMBOL_EXPOSURE frame -- point-to-all,
   * like every other broadcast, since more than one client may be looking at
   * this account. Both arrays are defensively narrowed here (they're
   * `unknown[]` on the wire) rather than trusted, same stance the rest of
   * this file takes toward EA-originated payloads.
   *
   * `rawPendingOrders` is empty against an EA build older than
   * BASKET_STATUS's `pendingOrders` field, which is exactly the case
   * computeSymbolExposure's defaulted parameter is there to keep reporting
   * pending_lots: 0 for.
   */
  /**
   * Rebuilds the legs of one grid from the last BASKET_STATUS this account
   * broadcast, for the MODIFY_GRID risk guard.
   *
   * Both halves matter and neither is optional. The open legs carry the risk
   * the trader has already committed; the pending ones carry what the same
   * shared stop would cost if they fill. Summing only one of them would
   * under-report exactly the case this guard exists for -- a grid part-filled
   * into a move, where widening the stop re-prices the fills as well as the
   * rest of the ladder.
   *
   * `legVolumes`/`legPrices` overrides are applied here rather than in the
   * guard, so the guard only ever sees final post-modify legs. Pass
   * `applyOverrides: false` for the as-is legs the guard compares against.
   */
  private collectGridLegs(
    accountId: string | undefined,
    payload: ModifyGridPayload,
    applyOverrides = true,
  ): GridLeg[] {
    if (!accountId) return [];
    const legs: GridLeg[] = [];

    for (const raw of this.lastBasketPositionsByAccount.get(accountId) ?? []) {
      const leg = asRecord(raw);
      if (!leg || leg.orderId !== payload.orderId) continue;
      if (typeof leg.openPrice !== "number" || typeof leg.volume !== "number") continue;
      // A filled leg's volume is not editable -- MODIFY_GRID's legVolumes
      // only ever resizes resting orders (see modifyGrid.schema.ts).
      legs.push({ kind: "OPEN", entryPrice: leg.openPrice, volume: leg.volume });
    }

    const volumeByLevel = new Map<number, number>();
    const priceByLevel = new Map<number, number>();
    if (applyOverrides) {
      for (const override of payload.legVolumes ?? []) {
        volumeByLevel.set(override.level, override.volume);
      }
      for (const override of payload.legPrices ?? []) {
        priceByLevel.set(override.level, override.price);
      }
    }

    for (const raw of this.lastPendingOrdersByAccount.get(accountId) ?? []) {
      const order = asRecord(raw);
      if (!order || order.orderId !== payload.orderId) continue;
      if (typeof order.price !== "number" || typeof order.volume !== "number") continue;
      const level = typeof order.level === "number" ? order.level : undefined;
      const volume = level !== undefined ? volumeByLevel.get(level) : undefined;
      const price = level !== undefined ? priceByLevel.get(level) : undefined;
      legs.push({ kind: "PENDING", entryPrice: price ?? order.price, volume: volume ?? order.volume });
    }

    return legs;
  }

  /** Every cached open position and resting pending order for one account, positions first. */
  private cachedLegs(accountId: string): unknown[] {
    return [
      ...(this.lastBasketPositionsByAccount.get(accountId) ?? []),
      ...(this.lastPendingOrdersByAccount.get(accountId) ?? []),
    ];
  }

  /**
   * The stop this grid's legs currently carry, read off whichever leg
   * reports one. Every leg of a grid shares the one outer SL by
   * construction (StrategyXGrid.mqh's SubmitGridLevel stamps it onto each),
   * so the first non-zero value is the grid's. Undefined when no leg reports
   * a stop, which the guard treats as "cannot prove this is a reduction".
   */
  private noteGridRiskTier(accountId: string, deployId: string, tier: keyof typeof GRID_RISK_TIER_PERCENT): void {
    let byDeploy = this.gridRiskTierByAccount.get(accountId);
    if (!byDeploy) {
      byDeploy = new Map();
      this.gridRiskTierByAccount.set(accountId, byDeploy);
    }
    byDeploy.set(deployId, GRID_RISK_TIER_PERCENT[tier]);
  }

  /** The 50/100% a Half/Full grid was deployed at, or undefined for an ordinary grid (see gridRiskTierByAccount). */
  private gridRiskTierPercent(accountId: string | undefined, deployId: string): number | undefined {
    if (!accountId) return undefined;
    return this.gridRiskTierByAccount.get(accountId)?.get(deployId);
  }

  private currentGridOuterSl(accountId: string | undefined, orderId: string): number | undefined {
    if (!accountId) return undefined;
    for (const raw of this.cachedLegs(accountId)) {
      const leg = asRecord(raw);
      if (!leg || leg.orderId !== orderId) continue;
      if (typeof leg.sl === "number" && leg.sl > 0) return leg.sl;
    }
    return undefined;
  }

  /**
   * tickValue/tickSize for the symbol this grid trades, resolved from the
   * per-symbol cache rather than the chart-symbol-only one so a grid on a
   * symbol other than the EA's attached chart still gets a real figure (the
   * app has to have subscribed to it, same precondition the exposure engine
   * has). Undefined leaves the guard to fail open.
   */
  private gridSymbolMeta(accountId: string | undefined, orderId: string): SymbolExposureMeta | undefined {
    if (!accountId) return undefined;
    for (const raw of this.cachedLegs(accountId)) {
      const leg = asRecord(raw);
      if (!leg || leg.orderId !== orderId || typeof leg.symbol !== "string") continue;
      return this.lastSymbolMetaBySymbolByAccount.get(accountId)?.get(leg.symbol);
    }
    return undefined;
  }

  private broadcastSymbolExposure(accountId: string, rawPositions: unknown[], rawPendingOrders: unknown[] = []): void {
    const positions: ExposurePosition[] = [];
    for (const raw of rawPositions) {
      const candidate = asRecord(raw);
      if (!candidate) continue;
      if (typeof candidate.symbol !== "string" || typeof candidate.volume !== "number") continue;
      positions.push({
        symbol: candidate.symbol,
        volume: candidate.volume,
        openPrice: typeof candidate.openPrice === "number" ? candidate.openPrice : undefined,
        sl: typeof candidate.sl === "number" ? candidate.sl : undefined,
      });
    }

    const pendingOrders: ExposurePendingOrder[] = [];
    for (const raw of rawPendingOrders) {
      const candidate = asRecord(raw);
      if (!candidate) continue;
      if (typeof candidate.symbol !== "string" || typeof candidate.volume !== "number") continue;
      pendingOrders.push({
        symbol: candidate.symbol,
        volume: candidate.volume,
        // A resting order's cost basis is its entry price, not an openPrice
        // it doesn't have yet -- see ExposurePendingOrder.
        price: typeof candidate.price === "number" ? candidate.price : undefined,
        sl: typeof candidate.sl === "number" ? candidate.sl : undefined,
      });
    }

    const metaBySymbol = this.lastSymbolMetaBySymbolByAccount.get(accountId) ?? new Map<string, SymbolExposureMeta>();
    const payload: SymbolExposurePayload = {
      entries: computeSymbolExposure(positions, metaBySymbol, pendingOrders),
      timestamp: Date.now(),
    };

    const message = JSON.stringify({ type: "SYMBOL_EXPOSURE", accountId, payload, timestamp: Date.now() });
    this.sendToEntitledClients(accountId, message);
  }

  /**
   * TradeUpdatePayload carries no `symbol` field -- this is the only place
   * one can be recovered, by matching `ticket` against the last cached
   * BASKET_STATUS positions snapshot ([lastBasketPositionsByAccount]).
   * Returns "UNKNOWN" (never guessed, never dropped) when the ticket wasn't
   * seen in that snapshot -- e.g. a position opened and closed within the
   * same InpBasketStatusIntervalSec window, or a bridge restart mid-position.
   */
  private resolveSymbolForTicket(accountId: string, ticket: number): string {
    const positions = this.lastBasketPositionsByAccount.get(accountId) ?? [];
    for (const raw of positions) {
      const candidate = asRecord(raw);
      if (candidate?.ticket === ticket && typeof candidate.symbol === "string") {
        return candidate.symbol;
      }
    }
    return "UNKNOWN";
  }

  private handleConnection(socket: WebSocket, request: AuthenticatedRequest): void {
    const id = randomUUID();
    const deviceId = request.deviceId ?? "unknown";
    const accounts = request.deviceAccounts ? new Set(request.deviceAccounts) : undefined;
    this.clients.set(socket, { id, missedHeartbeats: 0, deviceId, accounts });
    logger.info("Client connected", { clientId: id, deviceId, scopedAccounts: request.deviceAccounts });

    // The connect-time replay burst is filtered on the same scope as live
    // broadcasts -- otherwise a scoped device would be handed every other
    // account's balance, halt state and structure the instant it connected.
    const replay = (type: string, accountId: string, payload: unknown): void => {
      if (!this.clientMaySeeAccount(socket, accountId)) return;
      socket.send(JSON.stringify({ type, accountId, payload, timestamp: Date.now() }));
    };

    for (const [accountId, payload] of this.lastAccountInfoByAccount) {
      replay("ACCOUNT_INFO", accountId, payload);
    }
    for (const [accountId, payload] of this.lastBasketStatusByAccount) {
      replay("BASKET_STATUS", accountId, payload);
    }
    for (const [accountId, payload] of this.lastEmergencyHaltByAccount) {
      replay("EMERGENCY_HALT", accountId, payload);
    }
    for (const [accountId, payload] of this.lastMarketRegimeByAccount) {
      replay("MARKET_REGIME", accountId, payload);
    }
    for (const [accountId, payload] of this.lastMtfStructureByAccount) {
      replay("MTF_STRUCTURE", accountId, payload);
    }
    for (const [accountId, payload] of this.lastAutoStrategyStatusByAccount) {
      replay("AUTO_STRATEGY_STATUS", accountId, payload);
    }
    for (const [accountId, payload] of this.lastStrategyDeploysStatusByAccount) {
      replay("STRATEGY_DEPLOYS_STATUS", accountId, payload);
    }
    for (const [accountId, payload] of this.lastTradeZonesStatusByAccount) {
      replay("TRADE_ZONES_STATUS", accountId, payload);
    }
    for (const [accountId, payload] of this.lastEaConfigByAccount) {
      replay("EA_CONFIG", accountId, payload);
    }
    for (const [accountId, payload] of this.lastMarketWatchByAccount) {
      replay("MARKET_WATCH_SYMBOLS", accountId, this.enrichMarketWatch(accountId, payload));
    }
    // Built fresh rather than cached: "locked until 00:00" must be true at
    // the moment the app opens, including a lock that ended while no device
    // was connected.
    for (const state of this.tradingPlan?.states() ?? []) {
      replay("TRADING_PLAN_STATE", state.accountId, state);
    }

    socket.on("pong", () => {
      const state = this.clients.get(socket);
      if (state) state.missedHeartbeats = 0;
    });

    socket.on("message", (data) => this.handleMessage(socket, id, data));

    socket.on("close", () => {
      this.clients.delete(socket);
      // clientId is a fresh randomUUID() per connection (above), so this
      // entry is never revisited after disconnect -- clear it rather than
      // let the map grow for the life of the process across reconnects.
      this.assistantRequestTimestampsByClient.delete(id);
      this.newsRequestTimestampsByClient.delete(id);
      this.equityHistoryRequestTimestampsByClient.delete(id);
      this.terminalRequestTimestampsByClient.delete(id);
      logger.info("Client disconnected", { clientId: id });
    });

    socket.on("error", (err) => {
      logger.warn("Client socket error", { clientId: id, error: err.message });
    });
  }

  private handleMessage(socket: WebSocket, clientId: string, data: RawData): void {
    try {
      this.processMessage(socket, clientId, data);
    } finally {
      this.replyContext = undefined;
    }
  }

  private processMessage(socket: WebSocket, clientId: string, data: RawData): void {
    let parsed: unknown;
    try {
      parsed = JSON.parse(data.toString());
    } catch {
      this.sendError(socket, "INVALID_JSON", "Message is not valid JSON");
      return;
    }

    const envelopeCheck = validateEnvelopeShape(parsed);
    if (!envelopeCheck.valid) {
      this.sendError(socket, "INVALID_ENVELOPE", describeValidationFailure("message", envelopeCheck.errors));
      return;
    }

    const envelope = parsed as SignedEnvelope;

    if (this.nonceCache.has(envelope.nonce)) {
      this.sendError(socket, "REPLAY_DETECTED", "Nonce has already been used");
      logger.warn("Rejected message: replay detected", { clientId, nonce: envelope.nonce });
      return;
    }

    const verification = verifySignedEnvelope(config.hmac.secret, envelope, config.hmac.maxSkewMs);
    if (!verification.valid) {
      this.sendError(socket, "SIGNATURE_INVALID", describeVerifyFailure(verification.reason));
      logger.warn("Rejected message: signature verification failed", {
        clientId,
        reason: verification.reason,
      });
      return;
    }
    this.nonceCache.add(envelope.nonce);

    const type = envelope.type as MessageType;
    const payloadCheck = validatePayloadForType(type, envelope.payload);
    if (!payloadCheck.valid) {
      this.sendError(socket, "INVALID_PAYLOAD", describeValidationFailure("command", payloadCheck.errors));
      return;
    }

    // Single-execution guard. Only after signature verification, so an
    // unauthenticated frame can never read back a cached ACK, and scoped
    // per device so two phones can't collide on a msgId.
    if (envelope.msgId !== undefined) {
      const deviceId = this.clients.get(socket)?.deviceId ?? "unknown";
      const dedupKey = `${deviceId}:${envelope.msgId}`;
      const cachedAck = this.idempotencyCache.get(dedupKey);
      if (cachedAck !== undefined) {
        logger.info("Duplicate msgId: replaying original ACK, not executing", {
          clientId,
          type: envelope.type,
          msgId: envelope.msgId,
        });
        if (socket.readyState === WebSocket.OPEN) {
          socket.send(JSON.stringify({ ...(JSON.parse(cachedAck) as object), duplicate: true, timestamp: Date.now() }));
        }
        return;
      }
      this.replyContext = { socket, msgId: envelope.msgId, dedupKey };
    }

    const broadcast = envelope.broadcast === true;
    /** Routing target, passed through to relay.ts untouched -- that file stays the sole authority on delivery. */
    const accountId = envelope.accountId;
    /**
     * The command's own deployId/orderId, echoed on its ACK or ERROR along
     * with `accountId`. A copy trade sends one envelope per target account,
     * each with its own id, and this pair is the only way the app can tell
     * which account's leg a given reply belongs to.
     */
    const correlationId = this.correlationIdFor(envelope.payload);
    /**
     * Guard target: the same terminal relay.ts will deliver to, including
     * the single-terminal case where the app didn't name one. Used ONLY for
     * reading this account's cached telemetry in the pre-trade guards below.
     * See [resolveGuardAccountId].
     *
     * Left unresolved for a Trade Copier broadcast, which fans out to every
     * terminal at once: those are guarded per terminal instead (see the
     * pre-trade guards call below).
     */
    const guardAccountId = broadcast ? undefined : this.resolveGuardAccountId(accountId);
    const accountBalance = guardAccountId ? this.lastBalanceByAccount.get(guardAccountId) : undefined;

    // Terminal provisioning: answered by the bridge, never forwarded to the
    // EA (there is no EA yet for an account being added). Ahead of the
    // account-scope check below because its rule is stricter, not looser:
    // only an unrestricted device may manage terminals at all, whichever
    // account it names. Nothing here ever logs the payload -- it can carry
    // a password.
    if (
      type === "ADD_ACCOUNT" ||
      type === "RESTART_TERMINAL" ||
      type === "STOP_TERMINAL" ||
      type === "START_TERMINAL" ||
      type === "DELETE_TERMINAL" ||
      type === "LIST_MANAGED_TERMINALS"
    ) {
      this.handleTerminalManagement(socket, clientId, type, envelope.payload);
      return;
    }

    // Bridge-side alerts: one rule set for the whole bridge, and a
    // pnlThreshold rule reads every account's positions, so only an
    // unrestricted device may replace it -- same audience rule as terminal
    // management above. Places nothing, so it sits ahead of every guard.
    if (type === "SYNC_ALERT_RULES") {
      this.handleSyncAlertRules(socket, clientId, envelope.payload as SyncAlertRulesPayload);
      return;
    }

    // Scoping has to cut both ways. Filtering what a device can SEE while
    // still letting it command any account would be no protection at all --
    // it could still close another trader's positions, it just wouldn't
    // watch them do it.
    const scopeCheck = this.checkAccountScope(socket, accountId, broadcast);
    if (!scopeCheck.allowed) {
      this.sendError(socket, "ACCOUNT_NOT_AUTHORIZED", scopeCheck.reason, correlationId, accountId);
      logger.warn("Rejected message: device is not authorized for this account", {
        clientId,
        type,
        accountId,
        broadcast,
      });
      return;
    }

    // Dynamic Symbol Synchronization: answered here and now out of the
    // bridge's own symbol catalog -- no EA round-trip (relay.ts's
    // forwardedToEa omits it), so the app can refresh its symbol picker on
    // every open. Handled before the risk guards below for the same reason
    // GET_REGIME_SNAPSHOT is: it's a read, there is nothing to block. Same
    // reply-instead-of-ACK stance too, so opening the picker doesn't pop an
    // "<TYPE> accepted" order toast.
    if (type === "GET_AVAILABLE_SYMBOLS") {
      this.sendAvailableSymbols(socket, clientId, accountId);
      return;
    }

    // Trading plan: stored and enforced by the bridge, never forwarded to
    // the EA. After the account-scope check above (a plan belongs to one
    // account) and ahead of every guard, since it places nothing.
    if (type === "SET_TRADING_PLAN") {
      this.handleSetTradingPlan(socket, clientId, accountId, envelope.payload as SetTradingPlanPayload);
      return;
    }

    // Rolling 24h daily-loss cap (risk/gridRiskGuard.ts's
    // DailyRealizedLossTracker): the ledger lives on the bridge, not the
    // EA, so this is answered here and never forwarded (relay.ts's
    // forwardedToEa omits it) -- there is nothing for an EA to do with it.
    // Admin-only, same audience as RESET_SAFETY_LOCKOUT/terminal
    // management: this clears a capital-protection guard's memory of
    // recent losses, not a per-order judgement call. Ahead of every guard
    // below since it places nothing.
    if (type === "RESET_DAILY_LOSS_LIMIT") {
      this.handleResetDailyLossLimit(socket, clientId, accountId);
      return;
    }

    // Bridge Control Panel, app-facing half: writes the same control file
    // mt5_ea/ControlPanel.mqh's on-chart "Restart Bridge" button writes,
    // for supervisor.ts's BridgeSupervisor to act on. Admin-only, same
    // audience as terminal management -- restarting the bridge disconnects
    // every account routed through it, not just one. Ahead of every guard
    // below since it places nothing and is answered without ever reaching
    // relay.ts (there is no EA round-trip: this process itself may be
    // about to die).
    if (type === "RESTART_BRIDGE") {
      this.handleRestartBridge(socket, clientId, accountId);
      return;
    }

    // Real-Time Telemetry Fix: idle app-level heartbeat, answered here with
    // a plain ACK (which already carries wsServer's own send-time -- see
    // sendAck) and never forwarded to the EA. Kept ahead of the drawdown/
    // risk guards below since it places nothing; there's nothing to guard.
    if (type === "PING") {
      this.sendAck(socket, type);
      return;
    }

    // Translate a canonical symbol id (what the app's picker sends after the
    // trader chose e.g. "XAUUSD" while a different broker was connected)
    // into this terminal's own spelling, BEFORE the guards below read
    // payload.symbol -- otherwise the slippage/regime checks would compare
    // "XAUUSD" against a cached tick for "XAUUSDm" and silently fail open.
    // A no-op unless this account has exported a Market Watch containing a
    // confident match; broadcast commands are resolved per-terminal in
    // relay.ts instead, since one app-side symbol can need a different
    // spelling on each account.
    if (!broadcast) {
      envelope.payload = withResolvedSymbol(type, envelope.payload, accountId ?? this.resolveImplicitSymbolAccountId());
    }

    // Smart Strategy Recommendation Engine: answered here and now, straight
    // out of this bridge's own caches -- no EA round-trip (relay.ts's
    // forwardedToEa omits it), so the app can fire it on every deployment
    // screen open without touching the MT5 terminal. Handled before the
    // risk guards below because it is a read: it places nothing, so there
    // is nothing for a drawdown/daily-loss/slippage guard to block.
    //
    // Deliberately answered with a REGIME_SNAPSHOT frame INSTEAD of the
    // usual ACK, not in addition to one: the app surfaces every ACK as
    // "<TYPE> accepted" order feedback (dashboard_notifier.dart), and a
    // background analysis request popping that toast on screen open would
    // be noise. The reply itself is the acknowledgement.
    if (type === "GET_REGIME_SNAPSHOT") {
      this.sendRegimeSnapshot(socket, clientId, envelope.payload as GetRegimeSnapshotPayload, accountId, accountBalance);
      return;
    }

    // Multi-Timeframe Structure & POI Engine, cached read half. Same stance
    // as GET_REGIME_SNAPSHOT above in every respect: answered from this
    // bridge's own cache, handled before the risk guards because it places
    // nothing, and answered with a STRUCTURE_SNAPSHOT frame instead of an
    // ACK so it doesn't surface as order feedback.
    //
    // Its sibling REQUEST_STRUCTURE_ANALYSIS is deliberately absent here: a
    // re-run on a different timeframe preset reads bars this bridge has never
    // seen, so it falls through to relay.ts and reaches the EA.
    if (type === "GET_STRUCTURE_SNAPSHOT") {
      this.sendStructureSnapshot(socket, clientId, envelope.payload as GetStructureSnapshotPayload, accountId);
      return;
    }

    // Trade journal (persistence/tradeJournal.ts): same stance as
    // GET_REGIME_SNAPSHOT/GET_STRUCTURE_SNAPSHOT above -- answered directly
    // out of that account's own journal file, before the risk guards below
    // since it places nothing, reply-instead-of-ACK so it doesn't pop an
    // order toast. Placed after the withResolvedSymbol call above (not
    // alongside GET_AVAILABLE_SYMBOLS, which has no `symbol` field to
    // resolve): its optional `symbol` filter is app-facing canonical
    // (e.g. "XAUUSD"), while journal entries are stored under whatever the
    // EA itself reported in BASKET_STATUS -- the broker's own spelling
    // (e.g. "XAUUSDm" on Exness) -- so the filter must go through the same
    // canonical-to-broker resolution every other symbol-bearing type does,
    // or it would silently match nothing on a suffixed-symbol broker. See
    // symbolMapper.ts's SYMBOL_BEARING_TYPES.
    if (type === "GET_TRADE_HISTORY") {
      this.sendTradeHistory(socket, clientId, accountId, envelope.payload as Partial<GetTradeHistoryPayload> | undefined);
      return;
    }

    // Equity history (persistence/equityJournal.ts): the same stance as
    // GET_TRADE_HISTORY above -- a read answered from the bridge's own
    // files, before the risk guards since it places nothing, with a reply
    // instead of an ACK. It reads files, so the handler is asynchronous; it
    // catches everything itself and never rejects.
    if (type === "GET_EQUITY_HISTORY") {
      void this.sendEquityHistory(socket, clientId, accountId, envelope.payload as Partial<GetEquityHistoryPayload> | undefined);
      return;
    }

    // AI Assistant: same stance as GET_STRUCTURE_SNAPSHOT immediately above
    // -- answered directly, before the risk guards below, because it places
    // nothing (at most it returns settings *proposals*, data the app shows as
    // a confirm card; no assistant code can reach a send path). The context payload was already built and redacted app-side
    // (android_app's core/models/assistant_context.dart), so there is no
    // cache to consult here, only a provider call to make. That call is
    // genuinely async (an HTTP round-trip to the LLM), unlike every other
    // branch in this method -- handleAssistantQuery is fire-and-forget from
    // handleMessage's perspective (it catches its own errors and always
    // sends exactly one reply), so this stays a synchronous `void` call
    // rather than making the whole dispatcher async.
    if (type === "Q_ASSISTANT") {
      void this.handleAssistantQuery(socket, clientId, envelope.payload as QAssistantPayload, accountId);
      return;
    }

    // News feed (docs/NEWS_FEED_PLAN.md): same stance as GET_AVAILABLE_SYMBOLS
    // above -- answered directly from the bridge's own cache (here, the one
    // process-wide news/newsCache.ts snapshot, not an account-keyed one),
    // before the risk guards, because it places nothing. News is identical
    // for every account, so unlike every other branch here there is no
    // per-account resolution step at all.
    if (type === "GET_NEWS") {
      this.sendNewsFeed(socket, clientId);
      return;
    }

    // A zone belongs to one terminal: acting on every account's prices at
    // once is never what "place this zone" means.
    if (TRADE_ZONE_TYPES.has(type)) {
      const copier = checkTradeZoneNotBroadcast(broadcast === true);
      if (!copier.allowed) {
        this.sendError(socket, "BROADCAST_NOT_ALLOWED", copier.reason, correlationId, accountId);
        return;
      }
    }

    // A Half/Full grid risks a share of ONE account's balance the trader
    // confirmed for that account; copying it to every terminal would risk
    // the same share of each without that confirmation.
    if (type === "DEPLOY_STRATEGY_X" && broadcast === true && (envelope.payload as DeployStrategyXPayload | undefined)?.riskTier !== undefined) {
      this.sendError(socket, "BROADCAST_NOT_ALLOWED", "A Half or Full grid cannot be sent to every account at once.", correlationId, accountId);
      return;
    }

    // Pre-trade guards (drawdown, daily loss, grid risk, margin, regime,
    // slippage). A single-account command is checked once against its
    // resolved terminal. A Trade Copier broadcast is checked once PER
    // connected terminal, each against its own telemetry, and delivered only
    // to the terminals that pass -- a refused leg gets its own ERROR tagged
    // with that account so the app can tell which copy was skipped.
    let deliveryTargets: string[] | undefined;
    let payloadByAccount: Map<string, unknown> | undefined;
    if (broadcast && (PRE_TRADE_GUARDED_TYPES.has(type) || PLAN_ENTRY_TYPES.has(type))) {
      deliveryTargets = [];
      payloadByAccount = new Map();
      for (const targetAccountId of this.connectedAccountsProvider?.() ?? []) {
        // Each terminal gets its own copy, symbol-resolved to its own
        // spelling so the tick/margin lookups match (relay.ts resolves again
        // at delivery, which is a no-op on an already-resolved symbol).
        const perAccountPayload = structuredClone(withResolvedSymbol(type, envelope.payload, targetAccountId));
        const rejection = this.evaluatePreTradeGuards(type, perAccountPayload, targetAccountId, clientId, correlationId);
        if (rejection) {
          this.sendError(socket, rejection.code, rejection.reason, rejection.correlationId, targetAccountId);
          logger.warn("Trade Copier: skipped terminal, pre-trade guard refused", {
            clientId,
            type,
            accountId: targetAccountId,
            code: rejection.code,
          });
          continue;
        }
        deliveryTargets.push(targetAccountId);
        payloadByAccount.set(targetAccountId, perAccountPayload);
      }
      if (deliveryTargets.length === 0 && (this.connectedAccountsProvider?.() ?? []).length > 0) {
        // Every leg was refused and each already told the app why.
        return;
      }
    } else {
      const rejection = this.evaluatePreTradeGuards(type, envelope.payload, guardAccountId, clientId, correlationId);
      if (rejection) {
        this.sendError(socket, rejection.code, rejection.reason, rejection.correlationId, accountId);
        return;
      }
    }

    // Deliver FIRST, then acknowledge what actually happened. The app renders
    // an ACK as "<TYPE> accepted" order feedback, so ACKing ahead of delivery
    // told the trader an order had been accepted when the EA was disconnected
    // and it had reached nothing.
    //
    // With no handler wired at all there is nothing to deliver through, which
    // is a bridge misconfiguration rather than a command the trader can fix --
    // reported as undeliverable rather than silently ACKed.
    const delivery = this.messageHandler
      ? this.messageHandler(type, envelope.payload, {
          clientId,
          deviceId: this.clients.get(socket)?.deviceId ?? "unknown",
          timestamp: envelope.timestamp,
          accountId,
          broadcast,
          vpsReceivedMs: Date.now(),
          deliveryTargets,
          payloadByAccount,
        })
      : { delivered: false, reason: "Bridge has no EA relay wired up" };

    if (!delivery.delivered) {
      this.sendError(socket, "TERMINAL_NOT_CONNECTED", delivery.reason, correlationId, accountId);
      logger.warn("Command accepted by guards but not delivered to any terminal", {
        clientId,
        type,
        reason: delivery.reason,
      });
      return;
    }

    // Trading plan: an entry that reached a terminal counts against that
    // account's "maximum entries per day". Counted after delivery, so an
    // order that reached nothing is not held against the trader.
    if (this.tradingPlan && PLAN_COUNTED_TYPES.has(type)) {
      for (const targetAccountId of deliveryTargets ?? (guardAccountId ? [guardAccountId] : [])) {
        this.tradingPlan.noteEntry(targetAccountId);
      }
    }

    this.sendAck(socket, type, correlationId, accountId);
  }

  /**
   * The pre-trade risk guards, for ONE account.
   *
   * Returns the first guard that refuses the command, or undefined when it
   * may be delivered. Extracted from handleMessage so a Trade Copier
   * broadcast can run exactly the guards a single-account command does,
   * once per terminal, against that terminal's own cached balance, drawdown,
   * daily loss, tick and margin -- previously a broadcast skipped every one
   * of them (guardAccountId was left undefined and each guard fails open).
   *
   * `payload` may be mutated (DEPLOY_STRATEGY_X sets `is_dormant`), so a
   * caller fanning one payload out to several accounts must hand each its
   * own copy.
   */
  private checkSymbolAvailable(
    type: MessageType,
    payload: unknown,
    guardAccountId: string | undefined,
    correlationId: string | undefined
  ): GuardRejection | undefined {
    if (!SYMBOL_STRICT_TYPES.has(type) || !guardAccountId) return undefined;
    if (typeof payload !== "object" || payload === null) return undefined;
    const symbol = (payload as { symbol?: unknown }).symbol;
    if (typeof symbol !== "string" || symbol.length === 0) return undefined;

    const diagnosis = symbolCatalog.diagnose(guardAccountId, symbol);
    if (diagnosis.status === "no-catalog") {
      this.symbolRefreshRequester?.(guardAccountId);
      logger.warn("Symbol not verified: terminal has not exported its symbol list", { accountId: guardAccountId, type, symbol });
      return undefined;
    }
    if (diagnosis.status === "ok") return undefined;
    if (this.lastMarketWatchByAccount.get(guardAccountId)?.truncated) return undefined;

    const hint = diagnosis.sample.length > 0 ? ` Similar on this broker: ${diagnosis.sample.join(", ")}.` : "";
    const reason = `${symbol} is not available on this account's broker.${hint}`;
    logger.warn("Rejected: symbol not available on terminal", { accountId: guardAccountId, type, symbol });
    return { code: "SYMBOL_NOT_AVAILABLE", reason, correlationId };
  }

  private evaluatePreTradeGuards(
    type: MessageType,
    payload: unknown,
    guardAccountId: string | undefined,
    clientId: string,
    correlationId: string | undefined
  ): GuardRejection | undefined {
    const accountBalance = guardAccountId ? this.lastBalanceByAccount.get(guardAccountId) : undefined;

    // Symbol must exist on the target terminal. withResolvedSymbol is
    // best-effort and silently leaves an unmatched symbol alone, which the EA
    // then refuses with a bare REJECTED (no reason). Refuse here, naming the
    // symbol and the terminal's close matches. Skipped when the catalogue
    // was truncated (absence proves nothing) or has not been exported yet
    // (nothing to verify against; a refresh is requested for next time).
    const symbolRejection = this.checkSymbolAvailable(type, payload, guardAccountId, correlationId);
    if (symbolRejection) return symbolRejection;

    // Zones: capability first (fails closed), then the zone's own geometry.
    // Only for commands that open exposure; PAUSE and REMOVE always pass.
    if (TRADE_ZONE_EXPOSURE_TYPES.has(type) && guardAccountId && (this.connectedAccountsProvider?.() ?? []).includes(guardAccountId)) {
      const capability = checkTradeZoneCapability(this.lastTradeZonesStatusByAccount.has(guardAccountId));
      if (!capability.allowed) {
        return { code: "EA_CAPABILITY_MISSING", reason: capability.reason, correlationId };
      }
    }
    if (type === "DEPLOY_TRADE_ZONE") {
      const zone = payload as DeployTradeZonePayload;
      const geometry = checkTradeZoneGeometry(zone, {
        tick: guardAccountId ? this.lastTickByAccount.get(guardAccountId) : undefined,
        now: Date.now(),
      });
      if (!geometry.allowed) {
        logger.warn("Rejected DEPLOY_TRADE_ZONE: invalid zone", { clientId, accountId: guardAccountId, reason: geometry.reason });
        return { code: "TRADE_ZONE_INVALID", reason: geometry.reason, correlationId };
      }
    }

    // The trader's own plan (plan/tradingPlanStore.ts), ahead of the
    // bridge's limits: it is the cheapest check and the one the trader set
    // for themselves. It can only refuse. Not overridable -- there is no
    // "Trade Anyway" past a rule whose whole purpose is to hold when the
    // trader would rather it did not.
    if (guardAccountId && this.tradingPlan && PLAN_ENTRY_TYPES.has(type)) {
      const refusal = this.tradingPlan.check(
        guardAccountId,
        Date.now(),
        type === "EXECUTE_ORDER"
          ? { riskPercent: this.planOrderRiskPercent(guardAccountId, payload as ExecuteOrderPayload) }
          : type === "DEPLOY_TRADE_ZONE"
            ? { riskPercent: (payload as DeployTradeZonePayload).totalRiskPercent }
            : type === "RESUME_TRADE_ZONE"
              ? { riskPercent: this.cachedZoneRiskPercent(guardAccountId, (payload as { zoneId?: string }).zoneId) }
              : undefined
      );
      if (refusal) {
        logger.warn("Rejected message: trading plan refused a new entry", {
          clientId,
          type,
          accountId: guardAccountId,
          code: refusal.code,
        });
        return { code: refusal.code, reason: refusal.reason, correlationId };
      }
    }

    // Maximum Drawdown & Position Limits (CLAUDE.md Phase 6): hard-blocks
    // new trades and grid deploys once floating drawdown exceeds the
    // configured ceiling, independent of the per-order/per-grid risk
    // guards below. Checked first so a drawdown-blocked account never
    // falls through to the (cheaper to satisfy) grid/slippage checks.
    if (
      type === "EXECUTE_ORDER" ||
      type === "DEPLOY_STRATEGY_X" ||
      type === "DEPLOY_STRATEGY_Z_VWAP" ||
      type === "DEPLOY_STRATEGY_N_NIGHT_SCALP" ||
      type === "DEPLOY_STRATEGY_S_SWING" ||
      type === "DEPLOY_MAX_LOT_LADDER" ||
      type === "DEPLOY_TRADE_ZONE" ||
      type === "RESUME_TRADE_ZONE"
    ) {
      const drawdownCheck = checkDrawdown({
        floatingPnl: guardAccountId ? this.lastFloatingPnlByAccount.get(guardAccountId) : undefined,
        accountBalance,
      });
      // A FULL Max Lot ladder may waive this one guard (and only this one --
      // the daily-loss cap below still applies). See maxLotLadderGuard.ts.
      const ladderDrawdownOverride =
        type === "DEPLOY_MAX_LOT_LADDER" && isLadderDrawdownOverride(payload as DeployMaxLotLadderPayload);
      if (!drawdownCheck.allowed && ladderDrawdownOverride) {
        // Deliberate bypass of a capital-protection guard: always logged.
        logger.warn("DEPLOY_MAX_LOT_LADDER: DRAWDOWN_LIMIT_EXCEEDED overridden by client (Full risk ladder)", {
          clientId,
          ladderId: (payload as DeployMaxLotLadderPayload).ladderId,
          reason: drawdownCheck.reason,
        });
      }
      if (!drawdownCheck.allowed && !ladderDrawdownOverride) {
        const rejection: GuardRejection = { code: "DRAWDOWN_LIMIT_EXCEEDED", reason: drawdownCheck.reason, correlationId: correlationId };
        logger.warn("Rejected message: drawdown guard tripped", { clientId, type, accountId: guardAccountId, reason: drawdownCheck.reason });
        return rejection;
      }

      // Rolling 24h daily-loss cap (Phase RISK), checked right alongside
      // the floating-drawdown guard above -- same "new orders/deploys
      // only" scope, independent ceiling (realized losses, not floating).
      const dailyLossCheck = checkDailyLossLimit({
        realizedLossLast24h: guardAccountId ? this.realizedLoss24h(guardAccountId) : 0,
      });
      if (!dailyLossCheck.allowed) {
        const rejection: GuardRejection = { code: "DAILY_LOSS_LIMIT_EXCEEDED", reason: dailyLossCheck.reason, correlationId: correlationId };
        logger.warn("Rejected message: daily loss guard tripped", { clientId, type, accountId: guardAccountId, reason: dailyLossCheck.reason });
        return rejection;
      }
    }

    if (type === "DEPLOY_STRATEGY_X") {
      const gridPayload = payload as DeployStrategyXPayload;

      // lotWeights carries one weight per level, which JSON Schema can't
      // cross-check against gridLevels. A mismatched array would be refused
      // by the EA anyway; rejecting here gives the trader the reason now.
      if (gridPayload.lotWeights !== undefined && gridPayload.lotWeights.length !== gridPayload.gridLevels) {
        const reason = `lotWeights has ${gridPayload.lotWeights.length} weight(s) but the grid has ${gridPayload.gridLevels} level(s)`;
        const rejection: GuardRejection = { code: "INVALID_PAYLOAD", reason: reason, correlationId: gridPayload.deployId };
        logger.warn("Rejected DEPLOY_STRATEGY_X: lotWeights length mismatch", { clientId, reason });
        return rejection;
      }

      // Field pairings the schema can't express (tier <-> percent, tier ->
      // fixed lot, fixed lot vs lot split). Before every market-dependent
      // guard: an unpaired grid is refused whatever the market is doing.
      const tierCheck = checkGridRiskTier(gridPayload);
      if (!tierCheck.allowed) {
        const rejection: GuardRejection = {
          code: tierCheck.code ?? "GRID_RISK_EXCEEDED",
          reason: tierCheck.reason,
          correlationId: gridPayload.deployId,
        };
        logger.warn("Rejected DEPLOY_STRATEGY_X: risk tier pairing", { clientId, reason: tierCheck.reason });
        return rejection;
      }

      // Phase 13 Smart Market Regime Detection: pause automated grid
      // deployment/expansion while the EA's most recently broadcast regime
      // for this account is Trending AND the requested range overlaps the
      // current price (see gridRiskGuard.ts's checkMarketRegimeForGrid doc
      // comment). A Trending range that's still clear of price is instead
      // let through flagged is_dormant -- the EA holds it pending until
      // price reaches the range and ADX drops back below threshold.
      // Checked first, alongside the drawdown/daily-loss guards above --
      // cheapest reason to reject, and independent of the risk-percent/
      // margin checks below.
      // Only a reading computed for THIS grid's symbol counts: the EA analyses
      // its own chart symbol, so another instrument's ADX says nothing here.
      const cachedRegime = regimeIfForSymbol(
        guardAccountId ? this.lastMarketRegimeByAccount.get(guardAccountId) : undefined,
        gridPayload.symbol
      );
      const cachedTick = guardAccountId ? this.lastTickByAccount.get(guardAccountId) : undefined;
      const tickMatchesGridSymbol = cachedTick?.symbol === gridPayload.symbol;
      const regimeCheck = checkMarketRegimeForGrid({
        regime: cachedRegime?.regime,
        adx: cachedRegime?.adx,
        rangeStart: gridPayload.rangeStart,
        rangeEnd: gridPayload.rangeEnd,
        currentBid: tickMatchesGridSymbol ? cachedTick?.bid : undefined,
        currentAsk: tickMatchesGridSymbol ? cachedTick?.ask : undefined,
      });
      // "Trade Anyway": the trader may deliberately override this one guard
      // (risk/overridableGuards.ts). Scoped by name, so it cannot carry past
      // the drawdown/daily-loss/grid-risk/margin checks that run alongside
      // it -- those have no override path at all.
      const regimeOverridden = isOverridden("MARKET_REGIME_TRENDING", gridPayload.overrideGuard);
      if (!regimeCheck.allowed && !regimeOverridden) {
        const rejection: GuardRejection = { code: "MARKET_REGIME_TRENDING", reason: regimeCheck.reason, correlationId: gridPayload.deployId };
        logger.warn("Rejected DEPLOY_STRATEGY_X: market regime guard tripped", {
          clientId,
          reason: regimeCheck.reason,
          deployId: gridPayload.deployId,
        });
        return rejection;
      }
      if (!regimeCheck.allowed && regimeOverridden) {
        // Deliberate guard bypass -- always audit-visible in the log, even
        // though it was the trader's explicit choice.
        logger.warn("DEPLOY_STRATEGY_X: MARKET_REGIME_TRENDING overridden by client (Trade Anyway)", {
          clientId,
          deployId: gridPayload.deployId,
          reason: regimeCheck.reason,
        });
      }
      // An override never implies "deploy immediately" on its own: a range
      // still clear of price is dormant regardless, since there is nothing
      // to trade there yet. Activating one of those is ACTIVATE_DORMANT_GRID.
      if (regimeCheck.isDormant) {
        gridPayload.is_dormant = true;
        logger.info("DEPLOY_STRATEGY_X allowed as Dormant/Pending: range clear of a Trending market", {
          clientId,
          deployId: gridPayload.deployId,
        });
      }

      const riskCheck = checkGridRisk({
        totalRiskPercent: gridPayload.totalRiskPercent,
        accountBalance,
        riskTier: gridPayload.riskTier,
      });
      if (!riskCheck.allowed) {
        const rejection: GuardRejection = { code: "GRID_RISK_EXCEEDED", reason: riskCheck.reason, correlationId: correlationId };
        logger.warn("Rejected DEPLOY_STRATEGY_X: grid risk guard tripped", {
          clientId,
          reason: riskCheck.reason,
        });
        return rejection;
      }

      // A Half/Full grid is sized app-side to the edge of what the account
      // can carry to its stop, like a Max Lot ladder, so the 300% reserve
      // below would refuse every one of them by design. It gets the ladder's
      // own stale-data backstop instead: every leg filled must fit the free
      // margin. The EA re-checks with OrderCalcMargin before placing anything.
      if (gridPayload.riskTier !== undefined && gridPayload.lotPerLevel !== undefined) {
        const tierMargin = checkMaxLotLadderMargin({
          symbol: gridPayload.symbol,
          levels: gridLevelPrices(gridPayload.rangeStart, gridPayload.rangeEnd, gridPayload.gridLevels),
          lotPerLevel: gridPayload.lotPerLevel,
          freeMargin: guardAccountId ? this.lastFreeMarginByAccount.get(guardAccountId) : undefined,
          leverage: guardAccountId ? this.lastLeverageByAccount.get(guardAccountId) : undefined,
          symbolMeta: guardAccountId ? this.lastSymbolMetaByAccount.get(guardAccountId) : undefined,
        });
        if (!tierMargin.allowed) {
          const rejection: GuardRejection = { code: "MARGIN_REQUIREMENT_EXCEEDED", reason: tierMargin.reason, correlationId: gridPayload.deployId };
          logger.warn("Rejected DEPLOY_STRATEGY_X: tiered grid margin guard tripped", { clientId, reason: tierMargin.reason });
          return rejection;
        }
        if (guardAccountId) this.noteGridRiskTier(guardAccountId, gridPayload.deployId, gridPayload.riskTier);
      } else {
        // Free Margin Ratio pre-validation (Phase RISK): estimates the total
        // margin every proposed grid level would reserve and rejects the
        // deploy before it ever reaches the EA if free margin would fall
        // below config.risk.minFreeMarginRatioPercent of that total.
        const marginCheck = checkGridMarginRequirement({
          rangeStart: gridPayload.rangeStart,
          rangeEnd: gridPayload.rangeEnd,
          gridLevels: gridPayload.gridLevels,
          outerSL: gridPayload.outerSL,
          totalRiskPercent: gridPayload.totalRiskPercent,
          accountBalance,
          freeMargin: guardAccountId ? this.lastFreeMarginByAccount.get(guardAccountId) : undefined,
          leverage: guardAccountId ? this.lastLeverageByAccount.get(guardAccountId) : undefined,
          symbolMeta: guardAccountId ? this.lastSymbolMetaByAccount.get(guardAccountId) : undefined,
          direction: gridPayload.direction,
          lotWeights: gridPayload.lotWeights,
          lotPerLevel: gridPayload.lotPerLevel,
        });
        if (!marginCheck.allowed) {
          const rejection: GuardRejection = { code: "MARGIN_REQUIREMENT_EXCEEDED", reason: marginCheck.reason, correlationId: correlationId };
          logger.warn("Rejected DEPLOY_STRATEGY_X: free margin ratio guard tripped", {
            clientId,
            reason: marginCheck.reason,
          });
          return rejection;
        }
      }
    }

    if (type === "DEPLOY_MAX_LOT_LADDER") {
      const ladderPayload = payload as DeployMaxLotLadderPayload;
      const marginCheck = checkMaxLotLadderMargin({
        symbol: ladderPayload.symbol,
        levels: ladderPayload.levels,
        lotPerLevel: ladderPayload.lotPerLevel,
        freeMargin: guardAccountId ? this.lastFreeMarginByAccount.get(guardAccountId) : undefined,
        leverage: guardAccountId ? this.lastLeverageByAccount.get(guardAccountId) : undefined,
        symbolMeta: guardAccountId ? this.lastSymbolMetaByAccount.get(guardAccountId) : undefined,
      });
      if (!marginCheck.allowed) {
        const rejection: GuardRejection = { code: "MARGIN_REQUIREMENT_EXCEEDED", reason: marginCheck.reason, correlationId: ladderPayload.ladderId };
        logger.warn("Rejected DEPLOY_MAX_LOT_LADDER: margin guard tripped", { clientId, reason: marginCheck.reason });
        return rejection;
      }
    }

    if (type === "MODIFY_GRID") {
      const modifyPayload = payload as ModifyGridPayload;

      // Only a stop change or a leg re-price can move the risk figure --
      // re-pricing a TP bucket cannot make a loss larger, and a leg resize
      // is folded into the leg volumes below. Anything else skips the guard
      // rather than paying for a full leg sweep.
      const currentOuterSL = this.currentGridOuterSl(guardAccountId, modifyPayload.orderId);
      const newOuterSL = modifyPayload.outerSL ?? currentOuterSL;
      if (
        typeof newOuterSL === "number" &&
        (typeof modifyPayload.outerSL === "number" || (modifyPayload.legPrices?.length ?? 0) > 0)
      ) {
        const legs = this.collectGridLegs(guardAccountId, modifyPayload);
        const riskCheck = checkGridModifyRisk({
          legs,
          currentLegs: this.collectGridLegs(guardAccountId, modifyPayload, false),
          currentOuterSL,
          newOuterSL,
          symbolMeta: this.gridSymbolMeta(guardAccountId, modifyPayload.orderId),
          accountBalance,
          maxPercentOverride: this.gridRiskTierPercent(guardAccountId, modifyPayload.orderId),
        });
        if (!riskCheck.allowed) {
          const rejection: GuardRejection = { code: "GRID_RISK_EXCEEDED", reason: riskCheck.reason, correlationId: modifyPayload.orderId };
          logger.warn("Rejected MODIFY_GRID: combined open+pending grid risk guard tripped", {
            clientId,
            orderId: modifyPayload.orderId,
            reason: riskCheck.reason,
            projectedRiskUsd: riskCheck.projectedRiskUsd,
            currentRiskUsd: riskCheck.currentRiskUsd,
          });
          return rejection;
        }
      }
    }

    if (type === "DEPLOY_STRATEGY_Z_VWAP") {
      const zVwapPayload = payload as DeployStrategyZVwapPayload;

      // High-Frequency Risk Guard: three consecutive realized losses on
      // this strategy for this account today blocks further deploys until
      // midnight server time. Checked before the generic risk-% ceiling
      // below since it's the cheaper, strategy-specific reason to reject.
      if (guardAccountId) {
        const lossGuardCheck = this.zVwapLossGuard.checkAllowed(guardAccountId);
        if (!lossGuardCheck.allowed) {
          const rejection: GuardRejection = { code: "ZVWAP_CONSECUTIVE_LOSS_LIMIT", reason: lossGuardCheck.reason, correlationId: correlationId };
          logger.warn("Rejected DEPLOY_STRATEGY_Z_VWAP: consecutive-loss guard tripped", {
            clientId,
            reason: lossGuardCheck.reason,
          });
          return rejection;
        }
      }

      // Same account-risk ceiling DEPLOY_STRATEGY_X enforces (checkGridRisk
      // is generic over totalRiskPercent/accountBalance, not grid-specific).
      const riskCheck = checkGridRisk({ totalRiskPercent: zVwapPayload.totalRiskPercent, accountBalance });
      if (!riskCheck.allowed) {
        const rejection: GuardRejection = { code: "GRID_RISK_EXCEEDED", reason: riskCheck.reason, correlationId: correlationId };
        logger.warn("Rejected DEPLOY_STRATEGY_Z_VWAP: risk guard tripped", { clientId, reason: riskCheck.reason });
        return rejection;
      }

      // Registered so a later TRADE_UPDATE CLOSED for this deployId can be
      // correlated back to this strategy/account by the loss guard above.
      if (guardAccountId) this.zVwapLossGuard.registerDeploy(zVwapPayload.deployId, guardAccountId);
    }

    if (type === "DEPLOY_STRATEGY_N_NIGHT_SCALP" || type === "DEPLOY_STRATEGY_S_SWING" || type === "DEPLOY_TRADE_ZONE") {
      // Same account-risk ceiling as DEPLOY_STRATEGY_X/Z (checkGridRisk is
      // generic over totalRiskPercent/accountBalance).
      const standingPayload = payload as DeployStrategyNNightScalpPayload | DeployStrategySSwingPayload | DeployTradeZonePayload;
      const riskCheck = checkGridRisk({ totalRiskPercent: standingPayload.totalRiskPercent, accountBalance });
      if (!riskCheck.allowed) {
        const rejection: GuardRejection = { code: "GRID_RISK_EXCEEDED", reason: riskCheck.reason, correlationId: correlationId };
        logger.warn(`Rejected ${type}: risk guard tripped`, { clientId, reason: riskCheck.reason });
        return rejection;
      }
    }

    if (type === "EXECUTE_ORDER") {
      // Bridge Safety Rule (CLAUDE.md Phase 6): reject if the client's
      // submitted price has drifted too far from the broker's live tick.
      // Only meaningful when the cached tick is for the SAME symbol the
      // order targets -- the EA's TICK broadcasts are for its one attached
      // chart symbol only (see TickPayload's doc comment), so a mismatch
      // just means no live reference price is available yet and the check
      // is skipped rather than compared against the wrong symbol's price.
      const orderPayload = payload as ExecuteOrderPayload;
      const tick = guardAccountId ? this.lastTickByAccount.get(guardAccountId) : undefined;
      const symbolMeta = guardAccountId ? this.lastSymbolMetaByAccount.get(guardAccountId) : undefined;
      const tickMatchesSymbol = tick?.symbol === orderPayload.symbol;
      const slippageCheck = checkSlippage({
        side: orderPayload.side,
        // A re-anchored copy leg's `price` is the SOURCE broker's quote, used
        // by the EA as the reference its stops are shifted from -- comparing
        // it against this broker's tick would measure the feed offset, not
        // slippage, and refuse exactly the orders re-anchoring exists for.
        submittedPrice: orderPayload.reanchorStops === true ? undefined : orderPayload.price,
        currentBid: tickMatchesSymbol ? tick?.bid : undefined,
        currentAsk: tickMatchesSymbol ? tick?.ask : undefined,
        pipSize: symbolMeta ? pipSizeFromDigits(symbolMeta.point, symbolMeta.digits) : undefined,
      });
      if (!slippageCheck.allowed && !isOverridden("SLIPPAGE_EXCEEDED", orderPayload.overrideGuard)) {
        const rejection: GuardRejection = { code: "SLIPPAGE_EXCEEDED", reason: slippageCheck.reason, correlationId: correlationId };
        logger.warn("Rejected EXECUTE_ORDER: slippage guard tripped", { clientId, reason: slippageCheck.reason });
        return rejection;
      }
    }

    return undefined;
  }

  /**
   * Best-effort id tying an ERROR frame back to the command that caused it,
   * so the app can mark the right pending order as failed instead of guessing
   * "the last thing I sent" -- which races whenever more than one command is
   * in flight. Deploys carry `deployId`, single-ticket commands `orderId`;
   * anything else has nothing to correlate on and gets undefined.
   */
  private correlationIdFor(payload: unknown): string | undefined {
    const record = asRecord(payload);
    if (!record) return undefined;
    const candidate = record.deployId ?? record.orderId ?? record.zoneId;
    return typeof candidate === "string" ? candidate : undefined;
  }

  /**
   * Builds and sends the one-shot REGIME_SNAPSHOT reply to a
   * GET_REGIME_SNAPSHOT. Point-to-point to the asking socket only -- unlike
   * every other frame this class emits, it answers one client's question
   * and is meaningless to the others (each may be looking at a different
   * symbol/account), so it deliberately does not go through broadcast().
   */
  private sendRegimeSnapshot(
    socket: WebSocket,
    clientId: string,
    payload: GetRegimeSnapshotPayload,
    accountId: string | undefined,
    accountBalance: number | undefined
  ): void {
    // With no accountId and several terminals connected there is no single
    // account whose cached regime this could mean. Rather than picking one
    // arbitrarily, resolve it the same way relay.ts does for commands: a
    // lone known account is implied, anything else stays undefined and the
    // recommender answers UNKNOWN/NONE.
    const resolvedAccountId = accountId ?? this.resolveImplicitRegimeAccountId();
    const snapshot = this.buildRegimeSnapshot(resolvedAccountId, payload.symbol, accountBalance);

    this.sendReply(socket, "REGIME_SNAPSHOT", resolvedAccountId, snapshot);
    logger.debug("Answered GET_REGIME_SNAPSHOT", {
      clientId,
      accountId: resolvedAccountId,
      symbol: payload.symbol,
      regime: snapshot.regime,
      recommended: snapshot.recommended,
    });
  }

  /**
   * The REGIME_SNAPSHOT for one account + symbol, shared by GET_REGIME_SNAPSHOT
   * and the AI Assistant's get_market_regime lookup so both read identically.
   * `fallbackBalance` is only used when no account could be resolved.
   */
  private buildRegimeSnapshot(
    resolvedAccountId: string | undefined,
    symbol: string,
    fallbackBalance?: number
  ): RegimeSnapshotPayload {
    return recommendStrategy({
      requestedSymbol: symbol,
      regime: resolvedAccountId ? this.lastMarketRegimeByAccount.get(resolvedAccountId) : undefined,
      accountBalance: resolvedAccountId ? this.lastBalanceByAccount.get(resolvedAccountId) : fallbackBalance,
      floatingPnl: resolvedAccountId ? this.lastFloatingPnlByAccount.get(resolvedAccountId) : undefined,
      realizedLossLast24h: resolvedAccountId ? this.realizedLoss24h(resolvedAccountId) : 0,
      maxAccountDrawdownPercentOverride: resolvedAccountId
        ? extractLiveMaxDrawdownPercent(this.lastEaConfigByAccount.get(resolvedAccountId))
        : undefined,
    });
  }

  /** Single-account convenience, mirroring relay.ts's resolveImplicitAccountId: exactly one cached regime means there's no ambiguity about which account was meant. */
  private resolveImplicitRegimeAccountId(): string | undefined {
    const ids = [...this.lastMarketRegimeByAccount.keys()];
    return ids.length === 1 ? ids[0] : undefined;
  }

  /**
   * Builds and sends the one-shot STRUCTURE_SNAPSHOT reply to a
   * GET_STRUCTURE_SNAPSHOT. Point-to-point to the asking socket only, same
   * reasoning as [sendRegimeSnapshot]: it answers one client's question about
   * one symbol, and is meaningless to clients looking at another.
   *
   * Answered *instead of* the usual ACK, because the app renders every ACK as
   * order feedback and a background analysis read must not look like a
   * submitted trade.
   */
  private sendStructureSnapshot(
    socket: WebSocket,
    clientId: string,
    payload: GetStructureSnapshotPayload,
    accountId: string | undefined
  ): void {
    const resolvedAccountId = accountId ?? this.resolveImplicitStructureAccountId();
    const snapshot = buildStructureSnapshot({
      requestedSymbol: payload.symbol,
      structure: resolvedAccountId ? this.lastMtfStructureByAccount.get(resolvedAccountId) : undefined,
    });

    this.sendReply(socket, "STRUCTURE_SNAPSHOT", resolvedAccountId, snapshot);
    logger.debug("Answered GET_STRUCTURE_SNAPSHOT", {
      clientId,
      accountId: resolvedAccountId,
      symbol: payload.symbol,
      available: snapshot.available,
      preset: snapshot.preset,
    });
  }

  /** Same single-account convenience as [resolveImplicitRegimeAccountId], keyed on which terminals have reported a structural map. */
  private resolveImplicitStructureAccountId(): string | undefined {
    const ids = [...this.lastMtfStructureByAccount.keys()];
    return ids.length === 1 ? ids[0] : undefined;
  }

  /**
   * Answers a Q_ASSISTANT. Always sends exactly one reply -- ASSISTANT_RESPONSE
   * on success, or an ERROR (never a thrown/unhandled rejection, since
   * handleMessage calls this without awaiting it).
   *
   * The app's `payload.context` is the model's starting point. Anything it
   * needs beyond that -- trade history, stop-losses, market structure, news --
   * it asks for through the read-only lookups in assistant/tools.ts, which
   * read the caches and journal this class already holds for the asking
   * connection's account (see [buildAssistantDataSource]). Nothing here is
   * written to; no lookup can reach the EA.
   */
  private async handleAssistantQuery(
    socket: WebSocket,
    clientId: string,
    payload: QAssistantPayload,
    accountId: string | undefined
  ): Promise<void> {
    if (!this.assistantProvider) {
      this.sendError(socket, "ASSISTANT_UNAVAILABLE", "The AI Assistant is not configured on this bridge.");
      return;
    }

    const assistantLimit = config.assistant.maxRequestsPerMinutePerConnection;
    if (!checkSlidingMinute(this.assistantRequestTimestampsByClient, clientId, assistantLimit)) {
      this.sendError(
        socket,
        "ASSISTANT_UNAVAILABLE",
        `Too many questions -- wait a moment before asking another (max ${config.assistant.maxRequestsPerMinutePerConnection}/minute).`
      );
      return;
    }

    // A sink exists only when the app opted in. It can only collect data for
    // this reply; nothing here is forwarded to the EA.
    const proposalSink = payload.allowProposals === true ? createProposalSink() : undefined;

    let result: Awaited<ReturnType<typeof runAssistantAgent>>;
    try {
      result = await runAssistantAgent({
        provider: this.assistantProvider,
        system: buildAgentSystemPrompt(payload.context, Date.now(), { allowProposals: proposalSink !== undefined }),
        proposalSink,
        question: payload.question,
        history: payload.history,
        tools: proposalSink ? [...ASSISTANT_TOOL_DEFINITIONS, proposeSettingsChangeDefinition] : ASSISTANT_TOOL_DEFINITIONS,
        data: this.buildAssistantDataSource(this.resolveGuardAccountId(accountId)),
        maxToolRounds: config.assistant.maxToolRounds,
        deadlineMs: config.assistant.totalTimeoutMs,
      });
    } catch (error) {
      const detail = error instanceof LlmProviderError ? error.message : "The assistant could not answer that.";
      this.sendError(socket, "ASSISTANT_PROVIDER_ERROR", detail);
      logger.warn("Q_ASSISTANT provider call failed", { clientId, accountId, error });
      return;
    }

    this.sendReply(socket, "ASSISTANT_RESPONSE", accountId, {
      answer: result.answer,
      ...(result.toolsUsed.length > 0 ? { toolsUsed: result.toolsUsed } : {}),
      ...(result.proposals && result.proposals.length > 0 ? { proposals: result.proposals } : {}),
    } satisfies AssistantResponsePayload);
    // Tool names only: lookup arguments and results carry account data and stay out of the log.
    logger.debug("Answered Q_ASSISTANT", {
      clientId,
      accountId,
      questionLength: payload.question.length,
      historyTurns: payload.history?.length ?? 0,
      toolsUsed: result.toolsUsed,
      // Commands only, never payload values.
      proposals: result.proposals?.map((p) => p.command) ?? [],
    });
  }

  /**
   * The assistant's window onto this bridge's data, bound to one account up
   * front. With no resolvable account (several terminals connected and no
   * explicit id) every lookup reports "nothing" rather than guessing which
   * account was meant -- the same refuse-to-guess rule [resolveGuardAccountId]
   * applies to guards.
   */
  private buildAssistantDataSource(resolvedAccountId: string | undefined): AssistantDataSource {
    return {
      accountInfo: () => (resolvedAccountId ? this.lastAccountInfoByAccount.get(resolvedAccountId) : undefined),
      positions: () => (resolvedAccountId ? (this.lastBasketPositionsByAccount.get(resolvedAccountId) ?? []) : []),
      pendingOrders: () => (resolvedAccountId ? (this.lastPendingOrdersByAccount.get(resolvedAccountId) ?? []) : []),
      regimeSnapshot: (symbol) => this.buildRegimeSnapshot(resolvedAccountId, symbol),
      structureSnapshot: (symbol) =>
        buildStructureSnapshot({
          requestedSymbol: symbol,
          structure: resolvedAccountId ? this.lastMtfStructureByAccount.get(resolvedAccountId) : undefined,
        }),
      lastTick: () => (resolvedAccountId ? this.lastTickByAccount.get(resolvedAccountId) : undefined),
      tradeHistory: (filter) => (resolvedAccountId ? this.tradeJournal.read(resolvedAccountId, filter) : []),
      news: () => newsCache.get(),
      eaConfig: () => (resolvedAccountId ? this.lastEaConfigByAccount.get(resolvedAccountId) : undefined),
      nowMs: () => Date.now(),
    };
  }

  /**
   * Defensively narrows an EA-originated MTF_STRUCTURE before it is cached.
   * Returns undefined when the frame doesn't hold up, so a malformed payload
   * degrades to "no reading" rather than poisoning the cache and, through the
   * replay loop, every future client connection.
   *
   * The POI list is filtered rather than rejected wholesale -- one unusable
   * entry shouldn't discard four good levels -- and length-clamped so a
   * runaway EA build can't turn the connect-time replay burst into a flood.
   */
  private narrowMtfStructure(payload: unknown): MtfStructurePayload | undefined {
    const s = payload as Partial<MtfStructurePayload> | undefined;
    if (
      typeof s?.symbol !== "string" ||
      typeof s.timestamp !== "number" ||
      !STRUCTURE_PRESETS.has(s.preset as string) ||
      !MACRO_BIASES.has(s.macroBias as string) ||
      !SWING_BIASES.has(s.swingBias as string) ||
      !ENTRY_BIASES.has(s.entryBias as string)
    ) {
      return undefined;
    }

    // `unknown[]`, not the declared MtfPoi[]: this frame came off the wire
    // from the EA, so the static type is an expectation rather than a fact.
    const rawPois: unknown[] = Array.isArray(s.pois) ? s.pois : [];
    const pois: MtfPoi[] = [];
    for (const raw of rawPois) {
      const poi = asRecord(raw);
      if (!poi) continue;
      if (!POI_KINDS.has(poi.kind as string)) continue;
      if (typeof poi.price !== "number" || typeof poi.distancePips !== "number") continue;
      if (poi.side !== "ABOVE" && poi.side !== "BELOW" && poi.side !== "AT") continue;
      pois.push({
        kind: poi.kind as MtfPoi["kind"],
        timeframe: typeof poi.timeframe === "string" ? poi.timeframe : "",
        price: poi.price,
        side: poi.side,
        distancePips: poi.distancePips,
        near: poi.near === true,
      });
      if (pois.length >= MAX_RELAYED_POIS) break;
    }

    // The raw gap fields are taken out of the spread and replaced by their
    // narrowed form (absent entirely when the frame carries no usable
    // fvgTimeframes), so an unchecked list can never reach the replay cache.
    const { fvgs: _rawFvgs, fvgTimeframes: _rawFvgTimeframes, fvgLookbackBars: _rawFvgLookback, ...rest } =
      s as MtfStructurePayload;
    return {
      ...rest,
      pois,
      poiCount: pois.length,
      ...narrowFvgFields(s as Record<string, unknown>),
    };
  }

  /**
   * Pairs each exported broker name with its canonical id for the app's
   * symbol picker (`XAUUSDm` -> `XAUUSD`, `GOLD` -> `XAUUSD`). Reads the
   * pairing back out of symbolCatalog, which was populated from this same
   * export moments earlier, so the app and the bridge's own command
   * resolution can never disagree about what a name canonicalizes to.
   */
  private enrichMarketWatch(accountId: string, payload: MarketWatchSymbolsPayload): MarketWatchSymbolsBroadcast {
    return {
      ...payload,
      entries: symbolCatalog.list(accountId).map((entry) => ({ broker: entry.broker, canonical: entry.canonical })),
    };
  }

  /** Same single-account convenience as [resolveImplicitRegimeAccountId], keyed on which terminals have exported a Market Watch. */
  private resolveImplicitSymbolAccountId(): string | undefined {
    const ids = symbolCatalog.accountIds();
    return ids.length === 1 ? ids[0] : undefined;
  }

  /**
   * Builds and sends the one-shot AVAILABLE_SYMBOLS reply to a
   * GET_AVAILABLE_SYMBOLS. Point-to-point to the asking socket only, same
   * reasoning as [sendRegimeSnapshot]: it answers one client's question
   * about one terminal's Market Watch.
   *
   * An account with no cached export yet is answered with an empty,
   * `synced: false` list rather than silence -- the app needs to be able to
   * tell "this broker genuinely has no symbols" (impossible) from "MT5
   * hasn't reported in yet" (the real case) to show the right empty state.
   */
  private sendAvailableSymbols(socket: WebSocket, clientId: string, accountId: string | undefined): void {
    const resolvedAccountId = accountId ?? this.resolveImplicitSymbolAccountId();
    const symbols = resolvedAccountId ? symbolCatalog.list(resolvedAccountId) : [];
    const cached = resolvedAccountId ? this.lastMarketWatchByAccount.get(resolvedAccountId) : undefined;

    const payload: AvailableSymbolsPayload = {
      accountId: resolvedAccountId ?? null,
      symbols: symbols.map((entry) => ({ broker: entry.broker, canonical: entry.canonical })),
      synced: Boolean(resolvedAccountId && symbolCatalog.hasCatalog(resolvedAccountId)),
      truncated: cached?.truncated ?? false,
      timestamp: Date.now(),
    };

    this.sendReply(socket, "AVAILABLE_SYMBOLS", resolvedAccountId, payload);
    logger.debug("Answered GET_AVAILABLE_SYMBOLS", {
      clientId,
      accountId: resolvedAccountId,
      count: payload.symbols.length,
      synced: payload.synced,
    });

    // Nothing cached for this account: pull a fresh export so the picker
    // fills in shortly (as a MARKET_WATCH_SYMBOLS broadcast) even if the
    // EA's own on-connect export never made it. The reply above already
    // went out unsynced -- this doesn't block or amend it.
    if (!payload.synced) this.symbolRefreshRequester?.(resolvedAccountId);
  }

  /**
   * Builds and sends the one-shot TRADE_HISTORY reply to a
   * GET_TRADE_HISTORY, read straight from that account's own journal file
   * (persistence/tradeJournal.ts). Point-to-point to the asking socket only,
   * same reasoning as [sendAvailableSymbols]: a trade history is one
   * account's own, not something to broadcast to every connected client.
   *
   * An omitted `accountId` resolves the same way every other guard/read in
   * this file does ([resolveGuardAccountId]) -- the single connected
   * terminal when there is exactly one, undefined (and therefore an empty
   * history) otherwise. There is no "give me every account's history"
   * mode -- same one-account-at-a-time shape as GET_REGIME_SNAPSHOT.
   */
  private sendTradeHistory(
    socket: WebSocket,
    clientId: string,
    accountId: string | undefined,
    filter: Partial<GetTradeHistoryPayload> | undefined
  ): void {
    const resolvedAccountId = this.resolveGuardAccountId(accountId);
    const entries: TradeHistoryEntryPayload[] = resolvedAccountId
      ? this.tradeJournal.read(resolvedAccountId, {
          symbol: filter?.symbol,
          since: filter?.since,
          limit: filter?.limit,
        })
      : [];

    const responsePayload: TradeHistoryPayload = {
      accountId: resolvedAccountId ?? "",
      entries,
    };

    this.sendReply(socket, "TRADE_HISTORY", resolvedAccountId, responsePayload);
    logger.debug("Answered GET_TRADE_HISTORY", { clientId, accountId: resolvedAccountId, count: entries.length });
  }

  /**
   * Builds and sends the one-shot EQUITY_HISTORY reply to a
   * GET_EQUITY_HISTORY, read from that account's own equity files
   * (persistence/equityJournal.ts). Point-to-point to the asking socket,
   * and resolved to an account the same way [sendTradeHistory] is: the
   * named one, or the single connected terminal, or none (an empty reply).
   *
   * Never rejects. index.ts treats an unhandled rejection as fatal and
   * restarts the bridge, and a history that cannot be read must never be
   * able to do that -- a failed read is logged and answered as "no history".
   */
  private async sendEquityHistory(
    socket: WebSocket,
    clientId: string,
    accountId: string | undefined,
    filter: Partial<GetEquityHistoryPayload> | undefined
  ): Promise<void> {
    try {
      if (
        !checkSlidingMinute(this.equityHistoryRequestTimestampsByClient, clientId, EQUITY_HISTORY_MAX_REQUESTS_PER_MINUTE)
      ) {
        this.sendError(
          socket,
          "EQUITY_HISTORY_UNAVAILABLE",
          `Too many history requests -- wait a moment before trying again (max ${EQUITY_HISTORY_MAX_REQUESTS_PER_MINUTE}/minute).`,
          undefined,
          accountId
        );
        return;
      }

      const resolvedAccountId = this.resolveGuardAccountId(accountId);
      const journal = this.equityJournal;
      const dayOffsetMinutes = filter?.dayOffsetMinutes ?? 0;

      let history = NO_EQUITY_HISTORY;
      if (journal && resolvedAccountId) {
        try {
          history = await journal.read(resolvedAccountId, {
            since: filter?.since,
            maxPoints: filter?.maxPoints,
            dayOffsetMinutes,
          });
        } catch (err) {
          logger.warn("Could not read equity history; answering with none", {
            clientId,
            accountId: resolvedAccountId,
            error: err instanceof Error ? err.message : String(err),
          });
        }
      }

      const info = resolvedAccountId
        ? (this.lastAccountInfoByAccount.get(resolvedAccountId) as Partial<AccountInfoPayload> | undefined)
        : undefined;
      const responsePayload: EquityHistoryPayload = {
        accountId: resolvedAccountId ?? "",
        ...(typeof info?.currency === "string" ? { currency: info.currency } : {}),
        recording: journal?.recording ?? false,
        intervalSec: journal?.intervalSec ?? config.equityHistory.intervalSec,
        dayOffsetMinutes,
        recordingSince: history.recordingSince,
        // The EA does not report deposits or withdrawals -- see
        // EquityHistoryPayload's doc comment.
        flowsKnown: false,
        points: history.points,
        days: history.days,
        summary: history.summary,
      };

      this.sendReply(socket, "EQUITY_HISTORY", resolvedAccountId, responsePayload);
      logger.debug("Answered GET_EQUITY_HISTORY", {
        clientId,
        accountId: resolvedAccountId,
        points: history.points.length,
        days: history.days.length,
      });
    } catch (err) {
      logger.error("GET_EQUITY_HISTORY handler failed", {
        clientId,
        error: err instanceof Error ? err.message : String(err),
      });
    }
  }

  /**
   * Builds and sends the NEWS_FEED reply to a GET_NEWS. Point-to-point to
   * the asking socket only, like AVAILABLE_SYMBOLS/REGIME_SNAPSHOT -- but
   * unlike either, reads from the one process-wide news/newsCache.ts
   * snapshot rather than anything account-scoped, since news is identical
   * for every account.
   *
   * With no provider configured at all this sends NEWS_UNAVAILABLE instead
   * of a NEWS_FEED payload, mirroring handleAssistantQuery's stance for
   * Q_ASSISTANT -- a genuinely unconfigured feature is a different signal
   * from "configured, but nothing has been fetched successfully yet",
   * which is what NewsFeedPayload.available=false covers instead (see
   * schemas/types.ts's NewsFeedPayload doc comment).
   */
  private sendNewsFeed(socket: WebSocket, clientId: string): void {
    if (!this.newsProvider) {
      this.sendError(socket, "NEWS_UNAVAILABLE", "The news feed is not configured on this bridge.");
      return;
    }

    if (!checkSlidingMinute(this.newsRequestTimestampsByClient, clientId, config.news.maxRequestsPerMinutePerConnection)) {
      this.sendError(
        socket,
        "NEWS_UNAVAILABLE",
        `Too many refreshes -- wait a moment before trying again (max ${config.news.maxRequestsPerMinutePerConnection}/minute).`
      );
      return;
    }

    const payload: NewsFeedPayload = newsCache.get();

    // News is account-independent: no accountId key on the frame.
    this.sendReply(socket, "NEWS_FEED", undefined, payload);
    logger.debug("Answered GET_NEWS", {
      clientId,
      available: payload.available,
      stale: payload.stale,
      events: payload.events.length,
      headlines: payload.headlines.length,
    });
  }

  /**
   * ADD_ACCOUNT / RESTART_TERMINAL / LIST_MANAGED_TERMINALS.
   *
   * Admin-only: a device whose token is scoped to specific accounts is
   * refused outright. Launching and killing MT5 processes on the VPS is not
   * an account-level act -- a scoped device that could add terminals could
   * fill the VPS's memory, and one that could restart them could take
   * another trader's EA offline.
   *
   * ADD/RESTART get an ACK once the terminal has been launched; whether the
   * login worked arrives afterwards as TERMINAL_STATUS. Refusals (already
   * set up, limit reached, no template) come back as ERROR with the
   * provisioner's own code. The login rides on both as `accountId` so the
   * app can file them under the right row.
   */
  /**
   * Stores the app's alert-rule snapshot and answers with the merged state
   * (ALERT_RULES_STATE) instead of an ACK -- like the other bridge-answered
   * reads, so a background resync doesn't pop an "accepted" toast.
   */
  private handleSyncAlertRules(socket: WebSocket, clientId: string, payload: SyncAlertRulesPayload): void {
    if (!mayManageTerminals(this.clients.get(socket)?.accounts)) {
      this.sendError(socket, "ALERTS_NOT_AUTHORIZED", "Only a device with an unrestricted access token can sync alert rules.");
      logger.warn("Rejected SYNC_ALERT_RULES from a scoped device", { clientId });
      return;
    }
    if (!this.alertRules) {
      this.sendError(socket, "ALERTS_UNAVAILABLE", "Bridge-side alerts are not set up on this bridge.");
      return;
    }
    const state = this.alertRules.replaceAll(payload.rules);
    this.sendReply(socket, "ALERT_RULES_STATE", undefined, state);
    logger.debug("Synced alert rules", { clientId, rules: payload.rules.length });
  }

  /**
   * SET_TRADING_PLAN: stores one account's plan. Unrestricted devices only,
   * the same audience rule as SYNC_ALERT_RULES -- a device scoped to an
   * account can trade it but not rewrite its limits. Answered with the
   * resulting TRADING_PLAN_STATE (pushed to every device entitled to the
   * account, the sender included) instead of an ACK.
   */
  private handleSetTradingPlan(
    socket: WebSocket,
    clientId: string,
    accountId: string | undefined,
    payload: SetTradingPlanPayload
  ): void {
    if (!mayManageTerminals(this.clients.get(socket)?.accounts)) {
      this.sendError(socket, "PLAN_NOT_AUTHORIZED", "Only a device with an unrestricted access token can change a trading plan.", undefined, accountId);
      logger.warn("Rejected SET_TRADING_PLAN from a scoped device", { clientId });
      return;
    }
    const store = this.tradingPlan;
    if (!store) {
      this.sendError(socket, "PLAN_UNAVAILABLE", "Trading plans are not set up on this bridge.", undefined, accountId);
      return;
    }
    const resolvedAccountId = this.resolveGuardAccountId(accountId);
    // A plan for an account this bridge has never heard of would be a
    // record nothing can ever use; it is almost certainly a mistyped id.
    const known =
      resolvedAccountId !== undefined &&
      (store.has(resolvedAccountId) ||
        this.lastAccountInfoByAccount.has(resolvedAccountId) ||
        (this.connectedAccountsProvider?.() ?? []).includes(resolvedAccountId));
    if (!resolvedAccountId || !known) {
      this.sendError(
        socket,
        "PLAN_ACCOUNT_UNKNOWN",
        "Name a connected account for this plan. Several terminals are connected or the account is not known to the bridge.",
        undefined,
        accountId
      );
      return;
    }
    const windows = payload.rules.tradingHours?.windows;
    const windowProblem = windows ? invalidWindowReason(windows) : undefined;
    if (windowProblem) {
      this.sendError(socket, "INVALID_PAYLOAD", windowProblem, undefined, resolvedAccountId);
      return;
    }
    const state = store.setPlan(resolvedAccountId, payload);
    logger.info("Trading plan set", { clientId, accountId: resolvedAccountId, waiting: state.pending !== null });
  }

  /**
   * RESET_DAILY_LOSS_LIMIT: clears the bridge's own rolling 24h
   * realized-loss ledger (risk/gridRiskGuard.ts's DailyRealizedLossTracker)
   * for one account, so the next EXECUTE_ORDER/DEPLOY_* is judged against a
   * clean slate instead of the trailing losses that tripped
   * DAILY_LOSS_LIMIT_EXCEEDED. Same admin-only audience as
   * RESET_SAFETY_LOCKOUT/terminal management -- this resets a
   * capital-protection guard's memory, not a judgement call a scoped
   * device should be able to wave through.
   *
   * Deliberately does NOT touch the trade journal (persistence/
   * tradeJournal.ts): that stays the durable historical record. It also
   * does not touch plan/tradingPlanStore.ts's own PLAN_DAILY_LOSS lock --
   * that is the trader's own plan, a separate guard with its own day
   * boundary, and resetting one must not silently lift the other. A
   * trader who set both wants two explicit resets, not one.
   */
  private handleResetDailyLossLimit(socket: WebSocket, clientId: string, accountId: string | undefined): void {
    if (!mayManageTerminals(this.clients.get(socket)?.accounts)) {
      this.sendError(
        socket,
        "DAILY_LOSS_RESET_NOT_AUTHORIZED",
        "Only a device with an unrestricted access token can reset the daily loss limit.",
        undefined,
        accountId
      );
      logger.warn("Rejected RESET_DAILY_LOSS_LIMIT from a scoped device", { clientId });
      return;
    }
    const resolvedAccountId = this.resolveGuardAccountId(accountId);
    if (!resolvedAccountId) {
      this.sendError(
        socket,
        "ACCOUNT_AMBIGUOUS",
        "Name a connected account to reset. Several terminals are connected or none is.",
        undefined,
        accountId
      );
      return;
    }
    this.dailyLossTracker.clear(resolvedAccountId);
    // seedDailyLoss only ever loads once per account per process lifetime
    // (dailyLossSeeded gate) -- without dropping that flag too, the next
    // realizedLoss24h call would see "already seeded" and skip reloading,
    // which is correct (there is nothing to reload: clear() already wiped
    // the in-memory entries this seed would have populated), so no change
    // needed there. Kept as a comment, not a TODO: the gate is already
    // inert after a clear.
    this.sendAck(socket, "RESET_DAILY_LOSS_LIMIT", undefined, resolvedAccountId);
    logger.info("Daily loss limit ledger reset", { clientId, accountId: resolvedAccountId });
  }

  /**
   * RESTART_BRIDGE: writes supervisor.ts's control file with a RESTART
   * command, the app-facing twin of mt5_ea/ControlPanel.mqh's own
   * "Restart Bridge" button. Does not itself kill or respawn anything --
   * that only happens if an external BridgeSupervisor (npm run supervise)
   * is the one running and polling the file; a plain `npm start` never
   * reads it, so this silently does nothing in that mode, same gap the EA
   * panel's own status label already surfaces ("supervisor not running").
   * readStatus() lets this answer honestly instead of claiming success
   * either way.
   */
  private handleRestartBridge(socket: WebSocket, clientId: string, accountId: string | undefined): void {
    if (!mayManageTerminals(this.clients.get(socket)?.accounts)) {
      this.sendError(
        socket,
        "BRIDGE_RESTART_NOT_AUTHORIZED",
        "Only a device with an unrestricted access token can restart the bridge.",
        undefined,
        accountId
      );
      logger.warn("Rejected RESTART_BRIDGE from a scoped device", { clientId });
      return;
    }
    const status = readStatus();
    if (status === null) {
      this.sendError(
        socket,
        "BRIDGE_SUPERVISOR_NOT_RUNNING",
        "No bridge supervisor is polling for commands (the bridge is running via plain 'npm start', not 'npm run supervise'). " +
          "Restart it manually, or switch the VPS's Scheduled Task to run the supervisor.",
        undefined,
        accountId
      );
      logger.warn("RESTART_BRIDGE requested but no supervisor status file is fresh", { clientId });
      return;
    }
    try {
      writeControlCommand("RESTART");
    } catch (err) {
      this.sendError(socket, "BRIDGE_RESTART_FAILED", `Could not write the restart command: ${(err as Error).message}`, undefined, accountId);
      logger.error("Could not write RESTART_BRIDGE control command", { clientId, error: (err as Error).message });
      return;
    }
    // Confirms the command was written, not that the restart finished --
    // the process answering this request is the one about to be killed,
    // so there is no later point it could reply from. The app finds out
    // the restart actually happened the same way it already does for the
    // EA panel's own button: this socket drops and (every client's)
    // reconnect succeeds against the new process.
    this.sendAck(socket, "RESTART_BRIDGE", undefined, accountId);
    logger.warn("Bridge restart requested from the app; every connected account will disconnect momentarily", { clientId });
  }

  /**
   * What an EXECUTE_ORDER would lose at its stop, as a percent of the
   * balance, for the plan's risk-per-order rule. Entry price is the one the
   * app saw, else the live quote when the cached tick is for this symbol.
   * Null when the bridge lacks the price, the symbol's tick value or the
   * balance -- the rule then lets the order through (see orderRiskPercent).
   */
  private planOrderRiskPercent(accountId: string, order: ExecuteOrderPayload): number | null {
    const meta = this.lastSymbolMetaBySymbolByAccount.get(accountId)?.get(order.symbol);
    const tick = this.lastTickByAccount.get(accountId);
    const quote = tick?.symbol === order.symbol ? (order.side === "BUY" ? tick.ask : tick.bid) : undefined;
    return orderRiskPercent({
      volume: order.volume,
      entryPrice: order.price ?? quote,
      stopLoss: order.stopLoss,
      tickValue: meta?.tickValue,
      tickSize: meta?.tickSize,
      balance: this.lastBalanceByAccount.get(accountId),
    });
  }

  /**
   * The risk % of a zone the EA has reported, for the trader's per-order risk
   * rule on RESUME (re-placing a ladder is a new entry). Null when the zone is
   * not in the cache: the plan then skips that one rule, like every guard on
   * unknown data.
   */
  private cachedZoneRiskPercent(accountId: string, zoneId: string | undefined): number | null {
    const zone = this.lastTradeZonesStatusByAccount.get(accountId)?.zones.find((z) => z.zoneId === zoneId);
    return typeof zone?.totalRiskPercent === "number" ? zone.totalRiskPercent : null;
  }

  /**
   * Edge handling for a fresh TRADE_ZONES_STATUS: the optional alert on
   * approach / first fill, and a plan entry for every reentry (each re-placed
   * ladder is a new entry the trader's "entries per day" rule must see, even
   * though the EA placed it on its own).
   */
  private noteTradeZoneEdges(accountId: string, status: TradeZonesStatusPayload): void {
    const previous = this.previousTradeZonesByAccount.get(accountId);
    const edges = diffTradeZones(previous, status);
    this.previousTradeZonesByAccount.set(accountId, indexZones(status));
    for (let i = 0; i < edges.reentryPlacements; i += 1) this.tradingPlan?.noteEntry(accountId);
    for (const { zone, state } of edges.alerts) {
      void criticalEventNotifier.notify({
        kind: "TRADE_ZONE",
        accountId,
        dedupeKey: `${accountId}:TRADE_ZONE:${zone.zoneId}:${state}`,
        message:
          state === "APPROACHING"
            ? `Zone ${zone.direction === "BUY_ZONE" ? "Buy" : "Sell"} ${zone.symbol} ${zone.lowerPrice}-${zone.upperPrice} (${accountId}): price is ${zone.distancePips.toFixed(1)} pips away.`
            : `Zone ${zone.direction === "BUY_ZONE" ? "Buy" : "Sell"} ${zone.symbol} ${zone.lowerPrice}-${zone.upperPrice} (${accountId}): a limit order filled.`,
      });
    }
  }

  /**
   * Hands the plan the hand-opened positions in a BASKET_STATUS (not EA
   * managed, magic 0). Any that are new while the plan is refusing entries
   * are a breach the bridge could not prevent: counted, and reported
   * through the critical-event channel.
   */
  private noteHandOpenedPositions(accountId: string, positions: unknown[]): void {
    const store = this.tradingPlan;
    if (!store?.has(accountId)) return;
    const tickets: number[] = [];
    for (const raw of positions) {
      const position = asRecord(raw);
      if (position?.isManaged === false && position.magic === 0 && typeof position.ticket === "number") {
        tickets.push(position.ticket);
      }
    }
    const fresh = store.noteHandOpened(accountId, tickets);
    if (fresh.length === 0) return;
    const lockReason = store.state(accountId)?.lock?.reason ?? "";
    logger.warn("Trading plan: position opened by hand while entries were refused", { accountId, tickets: fresh });
    void criticalEventNotifier.notify({
      kind: "PLAN_BREAK",
      accountId,
      message: buildPlanBreakMessage(accountId, fresh, lockReason),
      dedupeKey: `plan-break:${accountId}:${fresh.join(",")}`,
    });
  }

  private handleTerminalManagement(socket: WebSocket, clientId: string, type: MessageType, payload: unknown): void {
    if (!mayManageTerminals(this.clients.get(socket)?.accounts)) {
      this.sendError(
        socket,
        "TERMINAL_MANAGEMENT_NOT_AUTHORIZED",
        "Only a device with an unrestricted access token can add or restart MT5 terminals."
      );
      logger.warn("Rejected terminal management from a scoped device", { clientId, type });
      return;
    }

    const provisioner = this.terminalProvisioner;
    if (type === "LIST_MANAGED_TERMINALS") {
      const reply = provisioner
        ? provisioner.list()
        : { available: false, reason: "Terminal provisioning is not set up on this bridge.", maxTerminals: 0, terminals: [] };
      this.sendReply(socket, "MANAGED_TERMINALS", undefined, reply);
      return;
    }

    const login = (payload as { login: string }).login;
    if (!provisioner) {
      this.sendError(socket, "PROVISIONING_UNAVAILABLE", "Terminal provisioning is not set up on this bridge.", undefined, login);
      return;
    }
    if (
      !checkSlidingMinute(
        this.terminalRequestTimestampsByClient,
        clientId,
        config.terminals.maxRequestsPerMinutePerConnection
      )
    ) {
      this.sendError(
        socket,
        "TERMINAL_RATE_LIMITED",
        `Too many terminal requests -- wait a moment (max ${config.terminals.maxRequestsPerMinutePerConnection}/minute).`,
        undefined,
        login
      );
      return;
    }

    let operation: Promise<unknown>;
    switch (type) {
      case "ADD_ACCOUNT":
        operation = provisioner.addAccount(payload as AddAccountPayload);
        break;
      case "STOP_TERMINAL":
        operation = provisioner.standby(login);
        break;
      case "START_TERMINAL":
        operation = provisioner.wake(login, (payload as RestartTerminalPayload).password);
        break;
      case "DELETE_TERMINAL":
        operation = provisioner.remove(login).then(() => this.purgeAccountState(login));
        break;
      default:
        operation = provisioner.restart(login, (payload as RestartTerminalPayload).password);
    }
    operation.then(
      (outcome) => {
        if (outcome === "attached") logger.info("ADD_ACCOUNT attached to an existing account", { clientId, login });
        this.sendAck(socket, type, undefined, login);
      },
      (err: unknown) => {
        const code = err instanceof ProvisioningError ? err.code : "PROVISIONING_FAILED";
        const detail = err instanceof Error ? err.message : String(err);
        logger.warn("Terminal management request refused", { clientId, type, login, code, detail });
        this.sendError(socket, code, detail, undefined, login);
      }
    );
  }

  /**
   * Sends a bridge-answered, point-to-point reply frame
   * (`{type, accountId, payload, timestamp}`). An undefined `accountId` is
   * dropped by JSON.stringify, so account-independent replies carry no
   * `accountId` key at all.
   */
  private sendReply(socket: WebSocket, type: string, accountId: string | undefined, payload: unknown): void {
    if (socket.readyState === WebSocket.OPEN) {
      socket.send(JSON.stringify({ type, accountId, payload, timestamp: Date.now() }));
    }
  }

  /**
   * `orderId`/`accountId` are the command's own correlation id and routing
   * target, when it had them -- optional so an app that ignores them (every
   * build before copy trading) parses the frame exactly as before. See the
   * `correlationId` comment in handleMessage.
   */
  private sendAck(socket: WebSocket, type: MessageType, orderId?: string, accountId?: string): void {
    const ctx = this.replyContext?.socket === socket ? this.replyContext : undefined;
    const frame = JSON.stringify({ type: "ACK", ackType: type, orderId, accountId, msgId: ctx?.msgId, timestamp: Date.now() });
    // Recorded even if the socket has already closed: the command WAS
    // accepted, and that lost ACK is exactly the case the app will retry.
    if (ctx) this.idempotencyCache.set(ctx.dedupKey, frame);
    if (socket.readyState === WebSocket.OPEN) {
      socket.send(frame);
    }
  }

  /**
   * `orderId` (a deployId or an EXECUTE_ORDER orderId) lets the app tie a
   * rejection back to the command that caused it -- without it the client
   * can only guess "the last thing I sent", which races whenever more than
   * one command is in flight. Required for the "Trade Anyway" retry to
   * resubmit the right payload.
   */
  private sendError(socket: WebSocket, code: string, detail?: string, orderId?: string, accountId?: string): void {
    // Echoes msgId but is never cached: a rejection must be re-evaluated on retry.
    const msgId = this.replyContext?.socket === socket ? this.replyContext.msgId : undefined;
    if (socket.readyState === WebSocket.OPEN) {
      socket.send(JSON.stringify({ type: "ERROR", code, detail, orderId, accountId, msgId, timestamp: Date.now() }));
    }
  }

  /** Pings every client every heartbeat interval; terminates anyone that's missed MISSED_HEARTBEAT_LIMIT consecutive pongs. */
  private startHeartbeat(): void {
    this.heartbeatTimer = setInterval(() => {
      for (const [socket, state] of this.clients) {
        if (state.missedHeartbeats >= MISSED_HEARTBEAT_LIMIT) {
          logger.warn("Terminating unresponsive client", { clientId: state.id, missedHeartbeats: state.missedHeartbeats });
          socket.terminate();
          this.clients.delete(socket);
          continue;
        }
        state.missedHeartbeats++;
        socket.ping();
      }
    }, config.heartbeat.intervalMs);
  }
}
