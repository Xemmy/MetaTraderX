/**
 * Every wire message type the bridge validates. The single list behind
 * `MessageType`, the envelope schema's `type` enum (envelope.schema.ts) and
 * -- via `Record<MessageType, ...>` -- validator.ts's payloadValidators.
 */
export const MESSAGE_TYPES = [
  "ACCOUNT_INFO",
  "EXECUTE_ORDER",
  "TRADE_UPDATE",
  "CLOSE_POSITION",
  "SET_GLOBAL_BREAKEVEN",
  "SET_GLOBAL_BREAKEVEN_TRAIL",
  "DEPLOY_STRATEGY_X",
  "DEPLOY_STRATEGY_Z_VWAP",
  "DEPLOY_STRATEGY_N_NIGHT_SCALP",
  "DEPLOY_STRATEGY_S_SWING",
  "DEPLOY_MAX_LOT_LADDER",
  "STOP_STRATEGY_DEPLOY",
  "DEPLOY_TRADE_ZONE",
  "PAUSE_TRADE_ZONE",
  "RESUME_TRADE_ZONE",
  "REMOVE_TRADE_ZONE",
  "CANCEL_PENDINGS",
  "CANCEL_PENDING_ORDER",
  "MODIFY_PENDING_ORDER",
  "CLOSE_ALL",
  "NUKE_ALL",
  "REVERSE_ALL",
  "PANIC_BREAKEVEN",
  "SET_BASKET_TARGET",
  "SET_BASKET_EQUITY_TRAIL",
  "SET_SYMBOL_BREAKEVEN_CLOSE",
  "SET_SYMBOL_BREAKEVEN_LOCK",
  "SCALE_OUT",
  "REDUCE_POSITION",
  "CLOSE_POSITIONS",
  "RESCUE_HEDGE",
  "SET_TIME_EXIT_RULE",
  "MODIFY_SL_TP",
  "SET_TP_LADDER",
  "MODIFY_GRID",
  "SET_RUNNER_ISOLATION",
  "SET_GRID_RUN_MODE",
  "GET_REGIME_SNAPSHOT",
  "GET_STRUCTURE_SNAPSHOT",
  "REQUEST_STRUCTURE_ANALYSIS",
  "GET_AVAILABLE_SYMBOLS",
  "RESET_ZONE",
  "RESET_SAFETY_LOCKOUT",
  "RESET_DAILY_LOSS_LIMIT",
  "RESTART_BRIDGE",
  "ACTIVATE_DORMANT_GRID",
  "ENABLE_AUTO_STRATEGY",
  "DISABLE_AUTO_STRATEGY",
  "SUBSCRIBE_SYMBOLS",
  "SET_EA_CONFIG",
  "START_PROFIT_CYCLE",
  "STOP_PROFIT_CYCLE",
  "Q_ASSISTANT",
  "GET_NEWS",
  "GET_TRADE_HISTORY",
  "GET_EQUITY_HISTORY",
  "SET_TRADING_PLAN",
  "ADD_ACCOUNT",
  "RESTART_TERMINAL",
  "STOP_TERMINAL",
  "START_TERMINAL",
  "DELETE_TERMINAL",
  "LIST_MANAGED_TERMINALS",
  "PING",
  "SYNC_ALERT_RULES",
] as const;

export type MessageType = (typeof MESSAGE_TYPES)[number];

/**
 * One symbol's trading specs -- nested under ACCOUNT_INFO's `symbol` field
 * for the EA's own attached chart symbol (BridgeEA.mq5's
 * BuildAccountInfoJson), and also the whole payload of a standalone
 * SYMBOL_INFO broadcast for any symbol a SUBSCRIBE_SYMBOLS named (Multi-
 * Symbol Price Streaming, BridgeEA.mq5's BuildSymbolInfoJson/
 * SendSymbolInfo -- both build this exact same shape). Not part of
 * accountInfoSchema/payloadValidators either way -- ACCOUNT_INFO and
 * SYMBOL_INFO are EA->bridge->app only, never validated against a schema
 * (see schemas/validator.ts) -- but real enough on the wire that the bridge
 * relies on `point`/`digits` for the max-slippage guard's pip-size
 * conversion (risk/slippageGuard.ts).
 */
export interface SymbolInfoPayload {
  name: string;
  digits: number;
  point: number;
  tickValue: number;
  tickSize: number;
  volumeMin: number;
  volumeMax: number;
  volumeStep: number;
  spreadPoints: number;
  contractSize: number;
  /**
   * SYMBOL_TRADE_STOPS_LEVEL: the broker's minimum distance, in points,
   * between an order's price and its stop. The Max Lot ladder keeps its last
   * limit order at least this far from the shared stop. Optional because an
   * EA build older than 4.20 doesn't send it; consumers treat absent as 0
   * and the broker refuses any order that turns out too close, which the EA
   * reports per order.
   */
  stopsLevelPoints?: number;
}

export interface AccountInfoPayload {
  broker: string;
  accountId: string;
  balance: number;
  equity: number;
  currency: string;
  leverage: number;
  server: string;
  symbol?: SymbolInfoPayload;
  /**
   * ACCOUNT_MARGIN_FREE (Phase RISK), used by the bridge's Free Margin
   * Ratio guard (risk/gridRiskGuard.ts's checkGridMarginRequirement) to
   * pre-validate a DEPLOY_STRATEGY_X's total estimated margin requirement
   * against actual free margin before it ever reaches the EA. Optional so
   * an older EA build that hasn't been updated to send it doesn't break
   * ACCOUNT_INFO parsing -- the margin guard simply fails open (same
   * stance every other risk guard here takes) until it's known.
   */
  marginFree?: number;
  /**
   * ACCOUNT_MARGIN_MODE, reported so the app can gate the Rescue Hedge
   * before offering it. On NETTING and EXCHANGE accounts an opposite-side
   * order REDUCES the existing position rather than opening a hedge
   * alongside it, so a hedge control there would do something completely
   * different from what its label says.
   *
   * Optional for the same reason `marginFree` is: an older EA build that
   * predates this field must not break ACCOUNT_INFO parsing. Consumers
   * treat `undefined` as "unknown" and fail CLOSED (hide the control) --
   * unlike the risk guards above, which fail open, because here the unknown
   * case would fire a trade command whose behaviour we cannot predict.
   */
  marginMode?: "HEDGING" | "NETTING" | "EXCHANGE" | "UNKNOWN";
  /** Convenience mirror of `marginMode === "HEDGING"`, sent by the same EA build. */
  hedgingSupported?: boolean;
  /**
   * ACCOUNT_MARGIN_SO_CALL / ACCOUNT_MARGIN_SO_SO / ACCOUNT_MARGIN_SO_MODE:
   * the broker's margin-call and stop-out levels, in percent of margin
   * (marginSoMode "PERCENT") or in account currency ("MONEY"). The Max Lot
   * ladder sizes itself so the stop-out is never reached before its own
   * stop. Optional because an EA build older than 4.20 doesn't send them;
   * the app then assumes a 50% stop-out, the most common retail setting,
   * rather than assuming there is none.
   */
  marginSoCall?: number;
  marginSoStopOut?: number;
  marginSoMode?: "PERCENT" | "MONEY";
  /**
   * ACCOUNT_LIMIT_ORDERS: the broker's cap on pending orders for the account,
   * 0 meaning no limit. Bounds a Max Lot ladder's order count. Optional for
   * the same older-EA reason; absent means unknown and only the app's own
   * "Max ladder orders" setting applies.
   */
  limitOrders?: number;
  /**
   * ACCOUNT_TRADE_MODE: whether this is a demo, contest or real-money account.
   * Drives the app's DEMO/LIVE badge so the trader always knows which kind of
   * account a command is about to hit. Absent on EA builds older than 4.23 --
   * the app shows the mode as unknown rather than guessing either way.
   */
  tradeMode?: "DEMO" | "CONTEST" | "REAL";
}

/**
 * EA->bridge->app only (BridgeEA.mq5's SendEmergencyHalt), not
 * app-originated -- not part of MessageType/payloadValidators, same as
 * TickPayload/BasketStatusPayload above. Fired once, the instant the EA's
 * local hard equity kill-switch trips (current equity below
 * peakEquity * (1 - MaxAccountDrawdownPercent/100)): the EA has already
 * cancelled every pending order and force-closed every position it owns,
 * and will keep rejecting new EXECUTE_ORDER/DEPLOY_STRATEGY_X commands
 * until the latch is deliberately cleared -- by restarting the EA, or by a
 * RESET_SAFETY_LOCKOUT (see SafetyLockoutClearedPayload below). The bridge
 * caches the latest one per account_id (wsServer.ts's
 * lastEmergencyHaltByAccount) and replays it to newly connecting clients,
 * same as ACCOUNT_INFO, so the app's Safety Lockout banner is correct even
 * for a client that connects after the halt fired.
 */
export interface EmergencyHaltPayload {
  reason: string;
  equity: number;
  peakEquity: number;
  drawdownPercent: number;
  maxDrawdownPercent: number;
  /**
   * How many owned positions the trip froze with an opposite-side hedge
   * instead of closing (BridgeEA.mq5's HedgeOrCloseAllOwnedPositions),
   * versus how many it closed outright -- either because hedging is off
   * (killSwitch.preferHedgeOnTrip), the account isn't HEDGING-mode, or the
   * hedge attempt itself failed and the EA fell back to closing. Optional so
   * an EA build older than this field still parses.
   */
  positionsHedged?: number;
  positionsClosed?: number;
  timestamp: number;
}

/**
 * EA->bridge->app only (BridgeEA.mq5's SendSafetyLockoutCleared), not
 * app-originated -- the inverse of EmergencyHaltPayload above, sent in
 * response to a RESET_SAFETY_LOCKOUT once the EA has actually unlatched.
 *
 * Receiving this is what drops the cached EMERGENCY_HALT for the account
 * (wsServer.ts), so the halt stops being replayed to newly connecting
 * clients; the app clears its Safety Lockout banner on this message and
 * never optimistically on send, so a reset that never reached a
 * disconnected EA correctly leaves the banner up.
 *
 * `peakEquity` is the freshly re-seeded high-water mark -- equal to
 * `equity`, since the EA re-seeds from current equity and discards the
 * pre-halt peak. There is no `reason`/`drawdownPercent`: nothing is in
 * drawdown at the moment the latch clears.
 */
export interface SafetyLockoutClearedPayload {
  equity: number;
  peakEquity: number;
  /**
   * The high-water mark that was just discarded, for display only ("peak
   * reset from $X to $Y") -- the guard itself never reads this again.
   * Absent against an EA build older than this field.
   */
  previousPeakEquity?: number;
  maxDrawdownPercent: number;
  timestamp: number;
}

/** EA->bridge->app only (BridgeEA.mq5's SendTickUpdate), not app-originated -- not part of MessageType/payloadValidators. */
export interface TickPayload {
  symbol: string;
  bid: number;
  ask: number;
  spreadPoints: number;
  timestamp: number;
}

/**
 * EA->bridge->app only (mt5_ea/MarketRegimeAnalyzer.mqh's BroadcastRegime),
 * not app-originated -- not part of MessageType/payloadValidators, same as
 * TickPayload/BasketStatusPayload above. Broadcast once per new candle
 * close on the EA's attached chart symbol/timeframe. The bridge caches the
 * latest one per account_id (wsServer.ts's lastMarketRegimeByAccount) and
 * uses it to gate DEPLOY_STRATEGY_X via risk/gridRiskGuard.ts's
 * checkMarketRegimeForGrid (Phase 13: "block automated grid expansions"
 * while the market is Trending).
 *
 * `direction` (Phase 4 Price & Trend Alerts): the signed SMA slope's sign
 * from MarketRegimeAnalyzer.mqh's Evaluate, independent of the
 * RANGING/TRENDING verdict above. Optional because a cached payload replayed
 * from before this field existed, or one from an EA build that predates it,
 * still has none -- the app's trendFlip evaluator (alert_evaluator.dart)
 * treats a missing direction as "no reading" rather than guessing.
 */
export interface MarketRegimePayload {
  symbol: string;
  regime: "RANGING" | "TRENDING";
  adx: number;
  atr: number;
  smaSlopePips: number;
  direction?: "UP" | "DOWN" | "FLAT";
  timestamp: number;
}

/**
 * Which timeframe triplet a structural reading was computed on. A closed set
 * rather than three free-form timeframe fields, so the app can never ask the
 * EA for an arbitrary combination -- mt5_ea/MtfStructureAnalyzer.mqh's
 * MtfResolvePreset is the single place the mapping lives:
 *
 *   SWING    -> D1  / H4  / M15   (the default; what the EA broadcasts on its own cadence)
 *   INTRADAY -> H4  / M15 / M5
 *   SCALP    -> M15 / M5  / M1
 */
export const STRUCTURE_PRESETS = ["SWING", "INTRADAY", "SCALP"] as const;
export type StructurePreset = (typeof STRUCTURE_PRESETS)[number];

export const STRUCTURE_MACRO_BIASES = ["RANGE_COMPRESSION", "EXPANSION", "UNKNOWN"] as const;
export type StructureMacroBias = (typeof STRUCTURE_MACRO_BIASES)[number];
export const STRUCTURE_SWING_BIASES = ["CONSOLIDATION", "NEUTRAL", "UNKNOWN"] as const;
export type StructureSwingBias = (typeof STRUCTURE_SWING_BIASES)[number];
export const STRUCTURE_ENTRY_BIASES = ["SWEEP_REVERT", "NEUTRAL", "UNKNOWN"] as const;
export type StructureEntryBias = (typeof STRUCTURE_ENTRY_BIASES)[number];

/** Whether the entry-TF 9/21 EMA just crossed, are pinched together (ratio-tested against entry ATR, same idiom as macro/swing bias), or neither. */
export type StructureTrendStatus = "BULLISH_CROSSOVER" | "BEARISH_CROSSOVER" | "COMPRESSION" | "NEUTRAL" | "UNKNOWN";
export type StructureStochZone = "OVERBOUGHT" | "OVERSOLD" | "NEUTRAL" | "UNKNOWN";
/** This IS a suggested trade direction -- see MtfStructurePayload's doc comment on why that's fine to broadcast (advisory, never executed) but not fine to hide behind vaguer wording. */
export type StructureDirectionalBias = "BULLISH" | "BEARISH" | "NEUTRAL" | "UNKNOWN";
/** HIGH: VWAP position, EMA trend and StochRSI all agree. MEDIUM: two of three. LOW: the NEUTRAL case. */
export type StructureConfidence = "HIGH" | "MEDIUM" | "LOW";

export const STRUCTURE_POI_KINDS = [
  "SESSION_SWEEP_HIGH",
  "SESSION_SWEEP_LOW",
  "MID_RANGE_EQUILIBRIUM",
  "HTF_SUPPORT_DEMAND",
  "HTF_RESISTANCE_SUPPLY",
] as const;
export type StructurePoiKind = (typeof STRUCTURE_POI_KINDS)[number];

/**
 * One point of interest on the structural map.
 *
 * `side` is deliberately geometric (ABOVE/BELOW/AT, relative to mid price)
 * and never "BUY"/"SELL": every payload in this protocol carrying BUY/SELL is
 * an execution payload (ExecuteOrderPayload, DeployStrategyXPayload), and
 * reusing that vocabulary here is the easiest way for an advisory level to be
 * mistaken for a signal.
 */
export interface MtfPoi {
  kind: StructurePoiKind;
  /** MQL5 period name of the timeframe this level was derived from ("D1", "H4", "M15", "M5", "M1"). */
  timeframe: string;
  price: number;
  side: "ABOVE" | "BELOW" | "AT";
  distancePips: number;
  /** True when `distancePips` is inside the EA's InpMtfProximityPips watch band. */
  near: boolean;
}

/**
 * Timeframes the EA's fair value gap ladder may report (its
 * MtfTimeframeFromString allow-list, InpMtfFvgTimeframes). MN1 is absent on
 * purpose: the trader-typed input must not be able to make the terminal copy
 * years of history.
 */
export const STRUCTURE_FVG_TIMEFRAMES = ["M1", "M5", "M15", "M30", "H1", "H4", "D1", "W1"] as const;
export type StructureFvgTimeframe = (typeof STRUCTURE_FVG_TIMEFRAMES)[number];

/**
 * One unfilled three-candle fair value gap (since EA 4.50).
 *
 * BULLISH: the third candle's low is above the first candle's high; BEARISH:
 * its high is below the first candle's low. `direction` names how that past
 * displacement candle moved -- standard FVG vocabulary, not a trade
 * instruction -- and `side` is the same geometric ABOVE/BELOW/AT relative to
 * mid price that MtfPoi uses, never BUY/SELL, for the same reason.
 *
 * `top`/`bottom` are what is STILL UNFILLED, not the original gap: every
 * later wick into the gap, the still-forming bar's included, shrinks it, and
 * `filledPercent` says how much of the original height has been traded into.
 * A gap traded through its far edge is gone and never reported. So a gap
 * price is trading inside reads as BELOW/ABOVE with a small `distancePips`
 * and a non-zero `filledPercent`; AT is only reported when mid price sits
 * within the unfilled remainder itself (e.g. half a spread above the bid
 * that printed the bar's high).
 *
 * Per timeframe the EA sends at most one gap per side: the nearest above,
 * the nearest below, and the newest one price is AT.
 */
export interface MtfFvg {
  timeframe: StructureFvgTimeframe;
  direction: "BULLISH" | "BEARISH";
  top: number;
  bottom: number;
  side: "ABOVE" | "BELOW" | "AT";
  /** Mid price to the nearest edge of the unfilled remainder; 0 when AT. */
  distancePips: number;
  /** Height of the unfilled remainder. */
  sizePips: number;
  /** 0 = untouched; approaches (never reaches) 100 as price trades into it. */
  filledPercent: number;
  /** Bars back to the gap's displacement (middle) candle on its own timeframe; 2 is the newest possible gap. */
  ageBars: number;
  /** True when `distancePips` is inside the EA's InpMtfProximityPips watch band, same as MtfPoi.near. */
  near: boolean;
}

/**
 * EA->bridge->app only (mt5_ea/MtfStructureAnalyzer.mqh's SendStructureError),
 * not app-originated -- not part of MessageType/payloadValidators, same as
 * MtfStructurePayload above.
 *
 * The EA's answer to a REQUEST_STRUCTURE_ANALYSIS it could NOT satisfy, so the
 * app can say why immediately instead of timing out and guessing. Point-in-time
 * event: NOT cached or replayed by the bridge (a client connecting later would
 * render a stale failure as news). Advisory only, like the rest of the engine;
 * nothing reads it for a guard decision.
 *
 * `requestId` is echoed from the request and is optional for the same reason
 * it is there: an app that sent none is not waiting on a specific reply.
 * `retryAfterSeconds` is present only for THROTTLED. An EA build predating
 * this frame simply never sends it, and the app falls back to its timeout.
 */
export interface StructureAnalysisErrorPayload {
  requestId?: string;
  symbol: string;
  preset: StructurePreset;
  /** DISABLED: InpMtfEnabled off or engine not initialised. UNKNOWN_SYMBOL: the terminal does not carry it. THROTTLED: inside the manual re-run gap. NO_HISTORY: bars not available yet. */
  reason: "DISABLED" | "UNKNOWN_SYMBOL" | "THROTTLED" | "NO_HISTORY";
  message: string;
  retryAfterSeconds?: number;
  timestamp: number;
}

/**
 * EA->bridge->app only (mt5_ea/MtfStructureAnalyzer.mqh's BroadcastStructure),
 * not app-originated -- not part of MessageType/payloadValidators, same as
 * TickPayload/MarketRegimePayload above.
 *
 * Unlike MarketRegimePayload, **nothing on the bridge reads this payload for
 * any guard decision**. It is cached purely so a newly connecting client sees
 * the current map immediately (wsServer.ts's lastMtfStructureByAccount), and
 * no risk module imports it. Keep it that way: turning a structural level into
 * a trade gate would change this from an advisory read into execution logic.
 *
 * Emitted on two paths: the EA's own periodic broadcast for
 * InpMtfDefaultPreset (`onDemand: false`), and a one-off answer to a
 * REQUEST_STRUCTURE_ANALYSIS (`onDemand: true`, `requestId` echoed). Only the
 * former is cached -- see wsServer.ts.
 *
 * `vwap` through `invalidationNote` are the Indicator Confluence Layer (entry
 * TF only): session VWAP + bands, 9/21 EMA trend, Stochastic RSI(14,3,3), and
 * a directional read (bias/confidence) with ATR-multiple entry/SL/TP levels.
 * This genuinely IS a suggested trade idea, unlike the geometric POIs above --
 * say so plainly rather than hiding it behind "advisory". What does NOT
 * change: still a number for the trader's own judgment, not an order --
 * nothing on the bridge reads these fields for a guard decision either, same
 * as the rest of this payload. No true CVD/order-flow reading is included:
 * MT5 exposes tick-volume (trade count) and close direction only, never real
 * bid/ask aggressor volume.
 *
 * All optional: an EA build predating this layer sends the rest of the
 * payload unchanged, and the app must keep parsing that older shape.
 */
export interface MtfStructurePayload {
  symbol: string;
  preset: StructurePreset;
  /** MQL5 period names for the resolved triplet, echoed so the app labels sections without re-deriving the mapping. */
  macroTf: string;
  swingTf: string;
  entryTf: string;
  /** Present only when this run answered a REQUEST_STRUCTURE_ANALYSIS, so the app can match it to its in-flight re-run. */
  requestId?: string;
  onDemand: boolean;
  macroBias: StructureMacroBias;
  swingBias: StructureSwingBias;
  entryBias: StructureEntryBias;
  macroHigh: number;
  macroLow: number;
  macroRangePips: number;
  macroAtr: number;
  swingHigh: number;
  swingLow: number;
  swingRangePips: number;
  swingAtr: number;
  /**
   * False when the Asian window produced too few bars to trust (a symbol that
   * doesn't trade during Asia, a holiday, a thin Sunday open). Both sweep POIs
   * are then omitted and `entryBias` is "UNKNOWN" -- the app must render the
   * absence, never a level at price 0.
   */
  asianValid: boolean;
  /** True once the window has fully elapsed; false while it is still forming. */
  asianComplete: boolean;
  asianHigh: number;
  asianLow: number;
  asianRangePips: number;
  asianBars: number;
  asianStartHourGmt: number;
  asianEndHourGmt: number;
  /**
   * The broker/GMT offset the EA actually resolved for this run. Echoed (and
   * surfaced in the app) so a misdetected offset is visible rather than
   * silently anchoring every session level to the wrong hours.
   */
  serverGmtOffsetMinutes: number;
  midPrice: number;
  poiCount: number;
  pois: MtfPoi[];

  // --- Indicator Confluence Layer (entry TF) -- see this interface's doc comment ---
  vwap?: number;
  vwapUpperBand1?: number;
  vwapLowerBand1?: number;
  vwapUpperBand2?: number;
  vwapLowerBand2?: number;
  ema9?: number;
  ema21?: number;
  trendStatus?: StructureTrendStatus;
  /** ATR on the entry TF, distinct from `macroAtr`/`swingAtr` above -- what `stopLoss`/`takeProfit1`/`takeProfit2` are sized off. */
  entryAtr?: number;
  stochK?: number;
  stochD?: number;
  stochZone?: StructureStochZone;
  directionalBias?: StructureDirectionalBias;
  confidence?: StructureConfidence;
  /**
   * 0 on every field below means "no setup" (directionalBias is NEUTRAL) --
   * same "0 means unset" convention PendingOrderPayload's sl/tp already use,
   * not a real price at zero.
   */
  entryZoneLow?: number;
  entryZoneHigh?: number;
  stopLoss?: number;
  takeProfit1?: number;
  takeProfit2?: number;
  /** Empty string when directionalBias is NEUTRAL -- no setup to invalidate. */
  invalidationNote?: string;

  // --- Fair value gaps (EA 4.50+) -- see MtfFvg. Advisory like the POIs:
  // nothing on the bridge reads them for a guard decision. All three are
  // optional because an older EA build (or one with InpMtfFvgEnabled off)
  // omits them entirely, and the app reads that absence as "this EA does not
  // report gaps", which is different from an empty list.
  /** Closed bars the EA scanned per timeframe (InpMtfFvgLookbackBars, clamped 10-1000). */
  fvgLookbackBars?: number;
  /**
   * The timeframes actually scanned for this reading, shortest first. A
   * configured timeframe missing here had too little history to scan this
   * time -- "not scanned", not "nothing open".
   */
  fvgTimeframes?: StructureFvgTimeframe[];
  fvgs?: MtfFvg[];

  timestamp: number;
}

/**
 * App->bridge only, answered by the bridge itself -- never forwarded to the EA
 * (relay.ts's forwardedToEa deliberately omits it), same stance as
 * GetRegimeSnapshotPayload below. Asks for the cached structural map for
 * `symbol`; the bridge replies with a single STRUCTURE_SNAPSHOT frame built by
 * analysis/structureSnapshot.ts. Read-only: no order fields, no trading
 * command results from it.
 */
export interface GetStructureSnapshotPayload {
  symbol: string;
}

/**
 * App->bridge->EA. The one analysis type that IS in relay.ts's forwardedToEa,
 * because it cannot be answered from cache: a re-run on a different preset
 * reads timeframes the EA has never reported, so the request has to reach MT5.
 *
 * Still strictly read-only -- it carries no order fields, the EA answers it
 * with an MTF_STRUCTURE broadcast and nothing else, and no code path from it
 * reaches OrderSend. Because it does consume MT5 tick budget on demand, the EA
 * rate-limits it (InpMtfMinManualIntervalSeconds).
 */
export interface RequestStructureAnalysisPayload {
  symbol: string;
  preset: StructurePreset;
  /** Opaque correlation id the EA echoes on the resulting MTF_STRUCTURE, so the app can match the reply to its in-flight re-run. */
  requestId?: string;
}

/**
 * Bridge->app reply to GET_STRUCTURE_SNAPSHOT. Sent point-to-point to the
 * requesting socket only, not broadcast, and never relayed to the EA.
 *
 * Deliberately carries no risk budget, unlike RegimeSnapshotPayload: a risk
 * budget belongs to a pre-trade sizing decision, and this feature makes none.
 */
export interface StructureSnapshotPayload {
  /** Echoes the requested symbol, so a reply arriving after the trader switched symbols can be discarded app-side. */
  symbol: string;
  /**
   * False when no MTF_STRUCTURE has been cached for this account yet, or the
   * cached one is for a different symbol. The app must render "no data", never
   * another instrument's levels.
   */
  available: boolean;
  preset: StructurePreset | null;
  macroTf: string | null;
  swingTf: string | null;
  entryTf: string | null;
  macroBias: StructureMacroBias;
  swingBias: StructureSwingBias;
  entryBias: StructureEntryBias;
  macroHigh: number | null;
  macroLow: number | null;
  macroRangePips: number | null;
  macroAtr: number | null;
  swingHigh: number | null;
  swingLow: number | null;
  swingRangePips: number | null;
  swingAtr: number | null;
  asianValid: boolean;
  asianComplete: boolean;
  asianHigh: number | null;
  asianLow: number | null;
  asianRangePips: number | null;
  asianBars: number | null;
  asianStartHourGmt: number | null;
  asianEndHourGmt: number | null;
  serverGmtOffsetMinutes: number | null;
  midPrice: number | null;
  /** Empty whenever `available` is false. */
  pois: MtfPoi[];

  // --- Indicator Confluence Layer -- see MtfStructurePayload's doc comment.
  // null whenever `available` is false, or the cached reading predates this
  // layer (an EA build that hasn't upgraded yet).
  vwap: number | null;
  vwapUpperBand1: number | null;
  vwapLowerBand1: number | null;
  vwapUpperBand2: number | null;
  vwapLowerBand2: number | null;
  ema9: number | null;
  ema21: number | null;
  trendStatus: StructureTrendStatus;
  entryAtr: number | null;
  stochK: number | null;
  stochD: number | null;
  stochZone: StructureStochZone;
  directionalBias: StructureDirectionalBias;
  confidence: StructureConfidence | null;
  entryZoneLow: number | null;
  entryZoneHigh: number | null;
  stopLoss: number | null;
  takeProfit1: number | null;
  takeProfit2: number | null;
  invalidationNote: string | null;

  // --- Fair value gaps -- see MtfStructurePayload. fvgTimeframes and
  // fvgLookbackBars are null whenever `available` is false or the cached
  // reading carries no gap data (EA build before 4.50, or InpMtfFvgEnabled
  // off); `fvgs` is then empty.
  fvgLookbackBars: number | null;
  fvgTimeframes: StructureFvgTimeframe[] | null;
  fvgs: MtfFvg[];

  /** Human-readable rationale, rendered verbatim by the app. */
  message: string;
  /** Epoch ms the EA stamped on the reading; null when there is none. */
  asOfMs: number | null;
  ageMs: number | null;
  /** True when `ageMs` exceeds config.analysis.structureStaleAfterMs -- still returned, just flagged. */
  stale: boolean;
}

/**
 * App->bridge only, and answered by the bridge itself -- never forwarded to
 * the EA (relay.ts's forwardedToEa deliberately omits it). Asks "what does
 * the market look like right now for `symbol`, and which strategy should I
 * deploy?"; the bridge replies with a single REGIME_SNAPSHOT frame built
 * from its own cached MARKET_REGIME for that account (see
 * analysis/strategyRecommender.ts). Pre-trade advice only: nothing about
 * this request or its reply places, sizes, or modifies an order.
 */
export interface GetRegimeSnapshotPayload {
  symbol: string;
}

/**
 * Bridge->app reply to GET_REGIME_SNAPSHOT (Smart Strategy Recommendation
 * Engine). Sent point-to-point to the requesting socket only, not
 * broadcast, and never relayed to the EA.
 *
 * `regime`/`recommended`/`adx_value`/`message` are the four fields the
 * Flutter RecommendationCard renders directly; the rest is supporting
 * context (the raw EA reading it was derived from, how fresh that reading
 * is, and the drawdown-aware risk budget below).
 */
export interface RegimeSnapshotPayload {
  /** Echoes the requested symbol, so a reply that arrives after the trader switched symbols can be discarded app-side. */
  symbol: string;
  /** "UNKNOWN" when no MARKET_REGIME has been cached for this account/symbol yet -- the app must not guess in that case. */
  regime: "RANGING" | "TRENDING" | "UNKNOWN";
  /** "NONE" whenever `regime` is "UNKNOWN": no data, no recommendation. */
  recommended: "STRATEGY_X_GRID" | "STRATEGY_Y_PULLBACK" | "NONE";
  /** Raw ADX from the EA reading this verdict came from; null when there is no reading yet. */
  adx_value: number | null;
  /** Human-readable rationale, rendered verbatim by the app. */
  message: string;
  /** The EA's own RANGING/TRENDING verdict, which also weighs SMA slope + HTF confirmation -- may be more permissive than the pure-ADX rule above. */
  eaRegime: "RANGING" | "TRENDING" | null;
  atr: number | null;
  smaSlopePips: number | null;
  /** Epoch ms the EA stamped on the reading this verdict came from; null when there is no reading yet. */
  asOfMs: number | null;
  /** Age of that reading in ms, null when there is no reading yet. */
  ageMs: number | null;
  /** True when `ageMs` exceeds config.analysis.regimeStaleAfterMs -- the reading is still returned, just flagged. */
  stale: boolean;
  risk: RegimeSnapshotRiskBudget;
}

/**
 * Drawdown-aware risk budget accompanying every REGIME_SNAPSHOT. Advisory
 * only -- the hard enforcement still lives in the EA's equity kill-switch
 * and the bridge's own DEPLOY_STRATEGY_X guards (risk/gridRiskGuard.ts);
 * this exists so the app can pre-empt a rejection instead of letting the
 * trader build a deploy that would only be refused at submit time.
 */
export interface RegimeSnapshotRiskBudget {
  /**
   * The hard account ceiling. Prefers the EA's own LIVE kill-switch value
   * (`killSwitch.effective.maxDrawdownPercent` off that account's cached
   * EA_CONFIG, extracted by wsServer.ts's `extractLiveMaxDrawdownPercent`
   * and passed in as `maxAccountDrawdownPercentOverride`) so this stays in
   * step with a runtime SET_EA_CONFIG change; falls back to the static
   * `config.risk.maxAccountDrawdownPercent` (80% by default) only when no
   * EA_CONFIG has been cached yet for the account. A live value of exactly
   * 0 means the trader has disabled the kill-switch -- see
   * `drawdownGuardDisabled` below, which is how that state is reported
   * rather than as a bare `0`.
   */
  maxAccountDrawdownPercent: number;
  /** How much of that ceiling is already spent (floating + trailing-24h realized loss, as a percent of balance); null when balance is unknown or the guard is disabled. */
  usedDrawdownPercent: number | null;
  /** What's left of the ceiling; null when balance is unknown or the guard is disabled. */
  remainingDrawdownPercent: number | null;
  /** The totalRiskPercent a new deploy should stay at or under: the smaller of the bridge's grid-risk cap and the remaining drawdown headroom (just the grid-risk cap when the guard is disabled). */
  suggestedMaxRiskPercent: number;
  /** True when the EA's live kill-switch ceiling is 0 -- disabled by the trader. `maxAccountDrawdownPercent` is 0 in this case; the app must render an explicit "disabled" state rather than "0% max drawdown". */
  drawdownGuardDisabled: boolean;
  /**
   * False when the EA has not reported its live kill-switch ceiling (no
   * EA_CONFIG cached for the account), so `maxAccountDrawdownPercent` is only
   * the bridge's static advisory default. The app must show the ceiling as
   * unknown ("--") rather than that number, and ignore
   * `remainingDrawdownPercent` (computed against the default). Absent on bridges older than 1.10.0 (treat as true).
   */
  ceilingKnown: boolean;
}

/**
 * One working (pending) order the EA owns, as reported on
 * [BasketStatusPayload.pendingOrders]. Grid legs that haven't filled yet
 * live here rather than in `positions` -- they are orders resting at the
 * broker, with no floating P&L to report until one of them fills.
 *
 * `gridId`/`level` are present only for Strategy X grid legs (magics inside
 * IsGridMagic's band, decoded via ParseGridMagic); a pending order belonging
 * to any other magic scheme omits them. `level` is what MODIFY_GRID's
 * `legVolumes` addresses a leg by.
 *
 * `typeTime`/`expiry` are carried for round-trip fidelity rather than
 * display: MT5's TRADE_ACTION_MODIFY is not a partial update -- every one of
 * price/sl/tp/type_time/expiration must be re-sent or the omitted ones are
 * wiped to 0 -- so anything that re-issues an order needs to know them.
 */
export interface PendingOrderPayload {
  ticket: number;
  /** The owning deploy's id (ResolveOrderIdForMagic), empty when the magic maps to no known deploy. */
  orderId: string;
  /**
   * Display label for the leg, e.g. "Grid-L3" -- same vocabulary as BasketStatus positions' `tranche`.
   * Since EA 4.23 the list follows the Basket Command Scope, so an order this EA didn't place can
   * appear too: "Manual" for one placed by hand (magic 0), "Foreign" for another EA's, both with an
   * empty `orderId`.
   */
  tranche: string;
  symbol: string;
  type: "BUY_LIMIT" | "SELL_LIMIT" | "BUY_STOP" | "SELL_STOP" | "BUY_STOP_LIMIT" | "SELL_STOP_LIMIT";
  direction: "BUY" | "SELL";
  volume: number;
  /** The resting entry price (ORDER_PRICE_OPEN). */
  price: number;
  /** 0 means unset, MT5's convention -- same as positions' sl/tp. */
  sl: number;
  tp: number;
  gridId?: number;
  level?: number;
  typeTime: "GTC" | "DAY" | "SPECIFIED" | "SPECIFIED_DAY";
  /** Epoch seconds, 0 = no expiration (the GTC case). */
  expiry: number;
}

/** CANCEL_PENDING_ORDER -- see cancelPendingOrder.schema.ts. */
export interface CancelPendingOrderPayload {
  ticket: number;
}

/** MODIFY_PENDING_ORDER -- see modifyPendingOrder.schema.ts. Omitted fields are left unchanged; sl/tp 0 removes, expiresInMinutes 0 = GTC. */
export interface ModifyPendingOrderPayload {
  ticket: number;
  price?: number;
  sl?: number;
  tp?: number;
  expiresInMinutes?: number;
}

/**
 * One symbol's buy/sell lot split and net-zero breakeven price -- see
 * [BasketStatusPayload.netExposure]. Built by BridgeEA.mq5's
 * BuildSymbolNetExposureJson (BasketManager.mqh) from exactly the positions
 * reported in `positions`, managed and unmanaged alike, so a manually-opened
 * hedge counts toward "what price makes this symbol flat" the same as one
 * the EA opened.
 */
export interface SymbolNetExposure {
  symbol: string;
  buyLots: number;
  sellLots: number;
  /** `buyLots - sellLots`. Positive = net long, negative = net short, 0 = fully hedged. */
  netLots: number;
  netSide: "BUY" | "SELL" | "FLAT";
  currentPrice: number;
  /**
   * The price at which this symbol's combined P&L (across every leg,
   * including accrued swap/commission) would be exactly zero. Null when
   * `netLots` is 0 -- fully hedged, so no price moves the total at all; see
   * `lockedPnl` instead.
   */
  breakevenPrice: number | null;
  /**
   * The fixed money result a fully-hedged symbol (`netLots === 0`) is locked
   * into regardless of where price goes -- the entry-price gap between the
   * offsetting buy/sell legs plus swap/commission. Null whenever
   * `breakevenPrice` is not null.
   */
  lockedPnl: number | null;
  /**
   * Approximate price at which THIS symbol alone moving would push equity
   * down to the kill-switch floor, assuming every other open symbol and cost
   * stays put -- "approximate" on purpose, not a precise multi-symbol solve.
   * Null when `netLots` is 0 (nothing this symbol's price does can trip the
   * guard on its own) or the kill-switch is disabled.
   */
  killSwitchTriggerPrice: number | null;
  /**
   * Approximate price at which THIS symbol alone moving would take equity
   * to zero -- the widest stop the net position could have before it risks
   * the whole account. Same simplification as `killSwitchTriggerPrice`
   * (every other symbol and cost held still), computed from the live quote
   * and current equity with the loss-side tick value, so it is right for
   * cross and non-USD-quoted symbols too. The broker's stop-out closes
   * positions BEFORE this price is reached. Null when `netLots` is 0, equity
   * is not positive, the symbol has no tick value, or (net long) the price
   * would be at or below zero. Absent on EA builds before 3.70.
   */
  accountWipeoutPrice?: number | null;
}

/**
 * Live pre-trip drawdown snapshot -- see [BasketStatusPayload.killSwitch].
 * Built by BridgeEA.mq5's BuildKillSwitchStatusJson. Before this field
 * existed, peak/floor/drawdown% only ever went out AFTER a trip, inside
 * EmergencyHaltPayload; there was no live view of the cushion beforehand.
 */
export interface KillSwitchLiveStatus {
  enabled: boolean;
  equity: number;
  peakEquity: number;
  /** `peakEquity * (1 - maxDrawdownPercent / 100)`. 0 when `enabled` is false. */
  equityFloor: number;
  /** `max(0, (1 - equity / peakEquity) * 100)`. */
  drawdownPercent: number;
  maxDrawdownPercent: number;
}

/** EA->bridge->app only (BridgeEA.mq5's SendBasketStatus), not app-originated -- not part of MessageType/payloadValidators. */
export interface BasketStatusPayload {
  /**
   * Floating P&L across the positions this EA OWNS -- deliberately narrow.
   *
   * risk/drawdownGuard.ts blocks new EXECUTE_ORDER/DEPLOY_STRATEGY_X off
   * this number, and analysis/strategyRecommender.ts reads it too. It must
   * keep meaning "the drawdown this EA is responsible for", so hand-opened
   * positions are reported in `unmanagedFloatingPnl` instead of being
   * folded in here -- otherwise the trader's own manual loss would start
   * refusing their EA orders.
   */
  totalFloatingPnl: number;
  /**
   * Floating P&L across positions this EA does NOT own (hand-opened, or
   * belonging to another EA on the same terminal), when the EA is
   * configured to report them. Absent on older EA builds. Display and
   * rescue sizing only -- no risk guard reads it.
   */
  unmanagedFloatingPnl?: number;
  /** `totalFloatingPnl + unmanagedFloatingPnl`, precomputed for display. */
  accountFloatingPnl?: number;
  /**
   * Which positions a basket command may currently write to -- the EA's
   * Basket Command Scope (BridgeEA.mq5's IsCommandableMagic):
   *
   *   "EA"         only positions this EA opened. The default.
   *   "EA_MANUAL"  plus positions opened by hand in the terminal (magic 0).
   *   "ALL"        plus positions belonging to another EA.
   *
   * Absent on EA builds older than the scope, which is equivalent to "EA".
   * The app needs this to say which trades a command will touch instead of
   * promising "every position" and meaning something narrower.
   */
  basketScope?: "EA" | "EA_MANUAL" | "ALL";
  /**
   * Floating P&L across exactly the positions `basketScope` covers -- the
   * number Global Basket Breakeven, Basket Target and Basket Equity Trail
   * actually arm on. Equals `totalFloatingPnl` at the default scope and
   * diverges once the scope widens.
   *
   * Deliberately a separate field from `totalFloatingPnl`: no risk guard reads
   * this one, so widening basket control cannot reach drawdownGuard.ts.
   */
  basketScopeFloatingPnl?: number;
  /**
   * Global Basket Breakeven's current arming threshold in account currency, so
   * the app can show what `breakevenEnabled` is waiting for rather than leaving
   * an armed-but-never-firing feature unexplained. Settable via SET_EA_CONFIG's
   * `globalBreakeven` group. Absent on older EA builds.
   */
  breakevenThresholdMoney?: number;
  /** How many unmanaged positions are in `positions`. */
  unmanagedCount?: number;
  /** True when unmanaged positions were capped and the list is incomplete. */
  unmanagedTruncated?: boolean;
  breakevenEnabled: boolean;
  breakevenLocked: boolean;
  /**
   * Whether the fee-inclusive trailing stop (SET_GLOBAL_BREAKEVEN_TRAIL) is
   * armed. Independent of `breakevenEnabled` -- it can be on while the trail
   * itself is inert because `breakevenLocked` is still false. Absent on EA
   * builds older than the trail feature, equivalent to false.
   */
  breakevenTrailEnabled?: boolean;
  /**
   * The trail's current step size in pips -- the minimum SL improvement
   * required before it sends another modify. Absent only on EA builds older
   * than the trail feature; every build that has the trail reports it,
   * whether or not the trail is armed.
   */
  breakevenTrailStepPips?: number;
  /**
   * Which locked legs the trail applies to (see
   * setGlobalBreakevenTrail.schema.ts's `coverage`). Absent on EA builds
   * older than the coverage option, which always trailed every leg --
   * equivalent to "ALL".
   */
  breakevenTrailCoverage?: BreakevenTrailCoverage;
  /**
   * Open positions. Untyped on the bridge (the app owns the shape); `sl`/`tp`
   * are the EFFECTIVE stop/take-profit -- the EA's virtual level when one is
   * held (see `VirtualSlTpConfigValues`), else the broker's -- so every
   * consumer of these numbers keeps working unchanged. Two optional booleans,
   * `slVirtual` / `tpVirtual`, say which field is virtual (held by the EA, not
   * on the chart or at the broker). Absent on an EA build older than the
   * feature, which reads as false: the level, if any, is the broker's.
   */
  positions: unknown[];
  /**
   * Working/pending orders this EA owns (see [PendingOrderPayload]).
   * Optional because an EA build older than this field simply omits it --
   * consumers must treat absent as empty, not as an error.
   *
   * Note that this array's presence is also why SendBasketStatus no longer
   * returns early on zero open positions: a grid whose legs are all still
   * resting has nothing in `positions` and would otherwise broadcast
   * nothing at all, leaving it invisible to the app.
   */
  pendingOrders?: unknown[];
  /** True when `pendingOrders` was capped and does not list every working order. */
  pendingTruncated?: boolean;
  /**
   * Per-symbol buy/sell lot split, net side, and breakeven/kill-switch
   * trigger prices -- see [SymbolNetExposure]. Absent (or empty) against an
   * EA build older than this field, which reported no such breakdown.
   */
  netExposure?: SymbolNetExposure[];
  /**
   * Live pre-trip drawdown snapshot -- see [KillSwitchLiveStatus]. Absent
   * against an EA build older than this field.
   */
  killSwitch?: KillSwitchLiveStatus;
  /**
   * Manual Risk Guard's live view of each hand-opened symbol + side group --
   * see [ManualRiskGroupStatus]. Present only while the guard is enabled;
   * absent on older EA builds. Display only: no bridge guard reads it.
   */
  manualRiskGroups?: ManualRiskGroupStatus[];
  /**
   * Manual TP Guard's live view of each hand-opened symbol + side group --
   * see [ManualTpGroupStatus]. Present only while the guard is enabled;
   * absent on older EA builds. Display only: no bridge guard reads it.
   */
  manualTpGroups?: ManualTpGroupStatus[];
  /**
   * Close on Reversal's live view of each symbol + side group it watches --
   * see [ReversalGroupStatus]. Present only while the guard is enabled;
   * absent on older EA builds. Display only: no bridge guard reads it.
   */
  reversalGroups?: ReversalGroupStatus[];
  timestamp: number;
}

/**
 * One symbol + side group under Close on Reversal (mt5_ea/ReversalGuard.mqh):
 * every position on the symbol + side inside the Basket Command Scope, minus
 * rescue and kill-switch hedge legs.
 */
export interface ReversalGroupStatus {
  symbol: string;
  side: "BUY" | "SELL";
  count: number;
  volume: number;
  /** Group P&L in account currency, net of swap and an estimated round-trip commission. */
  netMoney: number;
  /** Whether the group has reached the arming profit since it opened. */
  armed: boolean;
  /** Highest `netMoney` seen since arming; 0 while not armed. */
  peakMoney: number;
  /** The giveback close level: max(peak * (1 - givebackPercent/100), lockMoney). 0 while not armed. */
  closeAtMoney: number;
  /**
   *   WATCHING     not in enough profit to arm yet.
   *   ARMED        armed and above the close level; a reversal candle can still close it.
   *   CLOSING      a close was just submitted.
   *   BELOW_FLOOR  armed but net is at/below the floor (or a loss) -- the guard
   *                stands aside and leaves the trade to its own stop.
   */
  state: "WATCHING" | "ARMED" | "CLOSING" | "BELOW_FLOOR";
}

/**
 * One symbol + side group of hand-opened positions under the Manual TP
 * Guard (mt5_ea/ManualTpGuard.mqh). Every position in the group without a
 * trader-set TP shares one take profit `tp`, measured from `avgEntry`.
 */
export interface ManualTpGroupStatus {
  symbol: string;
  side: "BUY" | "SELL";
  /** Total lots across the group. */
  volume: number;
  /** Volume-weighted average open price. */
  avgEntry: number;
  /** The TP the guard targets (0 when it could not compute one -- see `state`). */
  tp: number;
  /**
   * Group profit in account currency if every position closes at `tp`,
   * commission and swap excluded. In MONEY mode this is the target (or a
   * hair above it, from rounding to the tick).
   */
  targetMoney: number;
  /** Positions in the group keeping a TP the trader set by hand. */
  traderTpCount: number;
  /**
   *   OK            every position carries `tp`, or the trader's own TP.
   *   PENDING       a TP modify is in flight.
   *   BEYOND_PRICE  price is already past `tp` (or inside the broker's stops
   *                 level of it), so no TP is written -- one next to the
   *                 price would close the trade. Retried on every sweep.
   *   ERROR         no TP could be computed or written; `note` says why.
   */
  state: "OK" | "PENDING" | "BEYOND_PRICE" | "ERROR";
  note?: string;
}

/**
 * One symbol + side group of hand-opened positions under the Manual Risk
 * Guard (mt5_ea/ManualRiskGuard.mqh). Every position in the group shares
 * one stop `sl`, placed so the group's total loss at that stop is
 * `budgetMoney` (percent of balance), commission and swap excluded.
 */
export interface ManualRiskGroupStatus {
  symbol: string;
  side: "BUY" | "SELL";
  /** Total lots across the group. */
  volume: number;
  /** Volume-weighted average open price. */
  avgEntry: number;
  /** The stop the guard is placing (0 when it could not compute one -- see `state`). */
  sl: number;
  /** Loss in account currency if every position in the group stops out at `sl`. */
  riskMoney: number;
  /** `riskPercent` of balance -- what `riskMoney` is held to. */
  budgetMoney: number;
  /**
   *   OK           every position carries `sl` (or a tighter one the trader set).
   *   OVER_BUDGET  the group was already losing more than the budget, so `sl`
   *                sits at the closest level the broker allows and `riskMoney`
   *                exceeds `budgetMoney`.
   *   PENDING      a stop modify is in flight.
   *   ERROR        no stop could be computed or written; `note` says why.
   */
  state: "OK" | "OVER_BUDGET" | "PENDING" | "ERROR";
  note?: string;
}

/**
 * One symbol's aggregated exposure -- see [SymbolExposurePayload].
 * `activeRiskUsd` is the sum of every protected open position's
 * price-distance-to-stop for this symbol, converted to account-currency
 * dollars; a position with no stop-loss set contributes 0 risk but still
 * counts toward `openLots`.
 */
export interface SymbolExposureEntry {
  symbol: string;
  openLots: number;
  /**
   * Total volume resting in working/pending orders on this symbol, from
   * BASKET_STATUS's `pendingOrders`. Stays 0 when talking to an EA build
   * older than that field, which reports open positions only.
   */
  pendingLots: number;
  activeRiskUsd: number;
}

/**
 * Bridge-derived, not EA-originated -- computed by wsServer.ts
 * (analysis/symbolExposure.ts's computeSymbolExposure) from every
 * BASKET_STATUS it relays, and broadcast immediately afterward under its own
 * `SYMBOL_EXPOSURE` type. Not part of MessageType (nothing sends this
 * upstream) or payloadValidators, same as TICK/BASKET_STATUS.
 *
 * Backs the Cumulative Exposure & Risk Engine's CumulativeRiskPreview widget
 * on the Flutter app's Command Bar Execution screen and the Positions
 * screen's Scale-In modal: `entries` covers every symbol with at least one
 * open position on this account, so the app looks up the one entry matching
 * whatever symbol the trader currently has selected.
 */
export interface SymbolExposurePayload {
  entries: SymbolExposureEntry[];
  timestamp: number;
}

export interface ExecuteOrderPayload {
  orderId: string;
  symbol: string;
  side: "BUY" | "SELL";
  volume: number;
  stopLoss: number;
  takeProfit?: number;
  comment?: string;
  /**
   * The price the client observed when the order was submitted, used only
   * by the bridge's max-slippage guard (risk/slippageGuard.ts) to reject
   * an order whose intended price has since drifted too far from the
   * broker's live tick -- purely a safety check, never forwarded to or
   * used by the EA itself (the EA always executes at the current market
   * price regardless of this field).
   */
  price?: number;
  /**
   * Cross-broker copy leg: shift stopLoss/takeProfit by (the EA's own entry -
   * `price`) before sending, keeping the stop distance across feeds. See
   * executeOrder.schema.ts. Optional -- only copy legs to another broker
   * set it, and an EA older than 3.30 ignores it.
   */
  reanchorStops?: boolean;
  /** "Trade Anyway": the one guard the trader chose to waive for this order. Bridge-only; never forwarded to the EA. */
  overrideGuard?: "SLIPPAGE_EXCEEDED";
}

export interface TradeUpdatePayload {
  orderId: string;
  ticket: number;
  status: "FILLED" | "PARTIAL" | "REJECTED" | "CLOSED" | "MODIFIED";
  price?: number;
  volume?: number;
  timestamp: number;
  tranche?: string;
  profit?: number;
  commission?: number;
  swap?: number;
  latencyMs?: number;
  /**
   * Phase 7 end-to-end execution trace (Touch Event -> VPS -> EA -> Broker
   * Fill), all epoch-ms wall-clock timestamps, present only on a tranche
   * entry fill that originated from an EXECUTE_ORDER the EA could still
   * correlate by magic (see BridgeEA.mq5's g_pendingExecutionTraces) --
   * absent for rejections, closes, and broker/server-triggered events the
   * same way `latencyMs` already is.
   */
  tMobileSentMs?: number;
  tVpsReceivedMs?: number;
  /** Second-resolution only (MQL5 has no reliable sub-second wall clock) -- diagnostic/timeline use, not for computing deltas against the millisecond-accurate mobile/bridge stamps above. */
  tEaReceivedMs?: number;
  /** Same second-resolution caveat as tEaReceivedMs. */
  tBrokerFilledMs?: number;
  /**
   * The full pipeline latency behind the UI's "Executed in Nms" badge.
   * Computed by the EA as (tVpsReceivedMs - tMobileSentMs) + latencyMs --
   * NOT tBrokerFilledMs - tMobileSentMs, which would difference a
   * millisecond-accurate stamp against a second-resolution one. See
   * BridgeEA.mq5's BuildTradeUpdateJson for the full rationale.
   */
  executionLatencyMs?: number;
  /** Why a REJECTED update was refused (EA validation text or broker comment), max 200 chars. Omitted otherwise. */
  reason?: string;
  /** Broker trade-server return code behind a REJECTED order, when there is one. */
  retcode?: number;
}

export interface ClosePositionPayload {
  ticket: number;
  reason?: string;
}

export interface SetGlobalBreakevenPayload {
  enabled: boolean;
}

/** Arms/disarms the fee-inclusive trailing stop layered on top of Global Basket Breakeven -- see setGlobalBreakevenTrail.schema.ts. */
export interface SetGlobalBreakevenTrailPayload {
  enabled: boolean;
  stepPips?: number;
  coverage?: BreakevenTrailCoverage;
}

/** Which locked legs Trail Past Breakeven moves -- see setGlobalBreakevenTrail.schema.ts. */
export type BreakevenTrailCoverage = "ALL" | "HALF";

/** See schemas/deployMaxLotLadder.schema.ts. */
export interface DeployMaxLotLadderPayload {
  ladderId: string;
  symbol: string;
  direction: "BUY" | "SELL";
  slPrice: number;
  riskPercent: 50 | 100;
  lotPerLevel: number;
  levels: number[];
  refPrice: number;
  overrideGuard?: "DRAWDOWN_LIMIT_EXCEEDED";
}

/**
 * EA->bridge->app only (mt5_ea/MaxLotLadder.mqh's SendLadderStatus), not
 * part of MessageType/payloadValidators. Sent when a ladder is placed
 * (ACTIVE, or REJECTED with `reason`), when its fill counts change, and once
 * when it ends (CLOSED: a position closed, so the EA cancelled the remaining
 * limits).
 *
 * Point-in-time, so the bridge does NOT cache and replay it: a client that
 * connects later would show a long-finished ladder as live. The app instead
 * rebuilds its view from the next status the EA sends, and the open
 * positions/pendings themselves still show in BASKET_STATUS.
 */
export interface MaxLotLadderStatusPayload {
  ladderId: string;
  symbol: string;
  state: "ACTIVE" | "CLOSED" | "REJECTED";
  /** Orders the EA placed (market fills plus accepted limits). */
  placed: number;
  /** Orders the broker refused while placing. */
  failed: number;
  /** Ladder positions currently open. */
  filled: number;
  /** Ladder limit orders still pending. */
  pending: number;
  riskPercent: 50 | 100;
  /**
   * True while this ladder holds the EA's equity kill-switch paused (FULL
   * ladders only -- see MaxLotLadder.mqh). The app shows it next to the
   * drawdown badge so the trader can see the account safety net is off.
   */
  killSwitchPaused: boolean;
  reason?: string;
}

export interface DeployStrategyXPayload {
  deployId: string;
  symbol: string;
  direction: "BUY" | "SELL";
  rangeStart: number;
  rangeEnd: number;
  gridLevels: number;
  outerSL: number;
  totalRiskPercent: number;
  /**
   * Three-level exit ladder, all optional and independent: levels are
   * bucketed into thirds by index (see mt5_ea/StrategyXGrid.mqh's
   * GridBucketForLevel) and every leg in a bucket gets that bucket's price
   * as its own take-profit. Omitting a bucket leaves those legs running
   * with no fixed take-profit, same as before this field existed.
   */
  tp1?: number;
  tp2?: number;
  tp3?: number;
  /**
   * Bridge-injected only -- never sent by the app (deployStrategyX.schema.ts
   * rejects it on the inbound envelope via additionalProperties: false).
   * Set to true by wsServer.ts's DEPLOY_STRATEGY_X handler when
   * checkMarketRegimeForGrid (gridRiskGuard.ts) lets a deploy through as
   * "Dormant / Pending" -- TRENDING regime, but the requested range is still
   * clear of price. Tells StrategyXGrid.mqh to hold every leg pending
   * instead of submitting them immediately; see that file's OnTick
   * dormant-grid handling.
   */
  is_dormant?: boolean;

  /**
   * Scalp Grid mode (deployStrategyX.schema.ts carries the full rules for
   * each). All optional, all default to off in the EA, so a payload without
   * them behaves exactly as it did before they existed.
   *
   * gridTpPercent          -- close this grid once its OWN floating P&L hits
   *                           this percent of balance.
   * gridTrailArmPercent    -- peak profit (percent of balance) at which the
   *                           give-back lock arms.
   * gridTrailGiveBackPercent -- percent of that peak given back that closes
   *                           the grid.
   * gridCycles             -- total cycles including the first; 1 = one-shot.
   * autoRecenter           -- EA slides the ladder onto the live tick at
   *                           deploy (and each recycle), preserving width and
   *                           outer-SL offset.
   */
  gridTpPercent?: number;
  gridTrailArmPercent?: number;
  gridTrailGiveBackPercent?: number;
  gridCycles?: number;
  autoRecenter?: boolean;

  /**
   * "Trade Anyway": names one guard the trader has deliberately overridden
   * for this deploy. Honoured only when the code matches the guard actually
   * firing AND is on risk/overridableGuards.ts's allow-list; every other
   * guard still runs. Unlike is_dormant this IS app-originated.
   */
  overrideGuard?: string;
  /**
   * Opt-in Chandelier ATR trailing stop for this deploy's positions (see
   * mt5_ea's UpdateChandelierTrail). Armed per deploy, not per leg: a grid
   * with one or two legs filled trails exactly those, immediately, without
   * waiting for the rest of the ladder. ATR period/multiplier/timeframe are
   * EA inputs rather than per-deploy fields.
   */
  trailingStop?: boolean;
  /**
   * Relative lot share per level, index 0 = the level nearest market (see
   * deployStrategyX.schema.ts). The EA rescales it so the whole ladder
   * stopping out still costs exactly `totalRiskPercent`. Optional because
   * omitted means the legacy equal-risk split, and an EA older than 3.20
   * ignores the field.
   */
  lotWeights?: number[];
  /** Fixed lot for every leg; `totalRiskPercent` becomes the ceiling (deployStrategyX.schema.ts). Not with `lotWeights`. */
  lotPerLevel?: number;
  /** 3 (default) = TP1/TP2/TP3 thirds; 4 = quarters, the last one a runner with no TP. */
  tpParts?: 3 | 4;
  /** HALF = 50%, FULL = 100% of balance at the stop; fixed-lot grids only. FULL pauses the EA kill-switch while live. */
  riskTier?: "HALF" | "FULL";
}

/**
 * EA->bridge->app only (StrategyXGrid.mqh's SendGridCycle), not
 * app-originated -- not part of MessageType/payloadValidators, same as
 * MarketRegimePayload/AutoStrategyStatusPayload above. Emitted once per
 * completed Scalp Grid cycle, at the moment the grid is verifiably empty of
 * both positions and pending orders, so `realizedProfit` reflects legs that
 * actually closed rather than a floating figure at the instant the close was
 * ordered.
 *
 * Fired on every completed cycle, including the final one where no recycle
 * follows (`cyclesRemaining: 0`), so the app always learns how a Scalp Grid
 * ended rather than inferring it from silence. Not cached or replayed by the
 * bridge -- it's a point-in-time event, unlike ACCOUNT_INFO/MARKET_REGIME.
 */
export interface GridCyclePayload {
  /** The grid's deployId, i.e. the same orderId SET_RUNNER_ISOLATION/RESET_ZONE address it by. */
  deployId: string;
  /** The EA's internal grid id (StrategyXGrid.mqh's g_gridSeq), for log correlation. */
  gridId: number;
  /** 1-based number of the cycle that just finished. */
  cycle: number;
  /** Total cycles this deploy was armed for (the payload's `gridCycles`). */
  cyclesTotal: number;
  /** Which exit ended the cycle. */
  reason: "TARGET" | "TRAIL";
  /** Combined P&L of the grid measured on the sweep before the close was ordered (profit + swap + commission). */
  realizedProfit: number;
  /** Highest combined P&L this cycle reached, i.e. what the give-back lock trailed. */
  peakProfit: number;
  /** Cycles left after this one; 0 means the grid is finished and will not re-arm. */
  cyclesRemaining: number;
  timestamp: number;
}

/**
 * App->bridge->EA: manually clears the Zone Exhaustion Guard for one grid
 * (see resetZone.schema.ts). `level` omitted resets every currently-exhausted
 * level in the grid; given, resets just that one. Whether `orderId` names a
 * live grid, and whether `level` (if given) exists on it, are EA-side checks.
 * The EA immediately resubmits a fresh pending order at each level actually
 * reset. Scoped strictly to the one named grid -- never account-wide, never
 * broadcast, same stance as SET_RUNNER_ISOLATION/MODIFY_SL_TP.
 */
export interface ResetZonePayload {
  /** The grid's deployId. */
  orderId: string;
  level?: number;
}

/**
 * One Zone Exhaustion Guard level, as reported by GRID_ZONE_STATUS
 * (mt5_ea/StrategyXGrid.mqh's SendGridZoneStatus). Wire-cased sibling of the
 * EA's disk-only BuildGridLevelJson (rearm_count/max_rearms/is_exhausted) --
 * that shape never reached the phone before this, which is what made "Reset
 * Zone" a blind button: no way to see which levels were exhausted, how many,
 * or how close any level was to its cap.
 */
export interface GridLevelZoneState {
  levelId: number;
  /** Total TP wins at this level so far, including the very first fill. */
  rearmCount: number;
  /** From InpMaxZoneRearms at registration time. */
  maxRearms: number;
  /** True once rearmCount reached maxRearms -- no further order is placed here until Reset Zone. */
  isExhausted: boolean;
}

/** One grid's levels, as reported by GRID_ZONE_STATUS. */
export interface GridZoneDeployStatus {
  /** The grid's deployId, same orderId RESET_ZONE/SET_RUNNER_ISOLATION address it by. */
  deployId: string;
  gridId: number;
  levels: GridLevelZoneState[];
}

/**
 * EA->bridge->app only (StrategyXGrid.mqh's SendGridZoneStatus), not
 * app-originated -- not part of MessageType/payloadValidators, same as
 * RescueStatusPayload/ProfitCycleStatusPayload. Same cadence as those two:
 * sent alongside SendBasketStatus/SendRescueStatus/SendProfitCycleStatus on
 * every InpBasketStatusIntervalSec tick.
 */
export interface GridZoneStatusPayload {
  deploys: GridZoneDeployStatus[];
  timestamp: number;
}

/**
 * EA->bridge->app only: what RESET_ZONE actually did (mt5_ea/StrategyXGrid.mqh's
 * HandleResetZone). The command's ACK ("Zone guard reset") only means the
 * command reached the terminal -- it fires the same way whether or not
 * anything was exhausted. This is the real outcome.
 */
export interface ResetZoneResultPayload {
  deployId: string;
  /** Null when the request targeted every exhausted level in the grid rather than one. */
  level: number | null;
  /** How many levels were actually reset and re-armed; 0 means nothing was exhausted. */
  resetCount: number;
  timestamp: number;
}

/**
 * EA->bridge->app only: what SCALE_OUT actually did (mt5_ea/BasketManager.mqh's
 * HandleScaleOut/ScaleOutAll). The command's ACK ("Scaled out") only means the
 * command reached the terminal -- it fires the same way whether every matched
 * position closed or every one was skipped (e.g. already sitting at the
 * broker's volume minimum, the bug this field exists to make visible again if
 * it ever regresses). This is the real outcome, sent once per SCALE_OUT.
 *
 * `matched` always equals `submitted + belowMinimum + submitFailed` --
 * ScaleOutAll folds the rare race of a position closing between its
 * PositionsTotal() enumeration and the close attempt into `submitFailed`,
 * since from the trader's perspective both mean "this leg did not get
 * scaled out".
 */
export interface ScaleOutResultPayload {
  percent: number;
  /** Positions the Basket Command Scope (IsCommandableMagic) and rescue-adoption filter let this SCALE_OUT act on at all. */
  matched: number;
  /** Of matched, how many were actually queued to the broker via OrderSendAsync. */
  submitted: number;
  /** Of matched, the broker reports no usable SYMBOL_VOLUME_MIN for the symbol, so there is no safe volume to close at all. */
  belowMinimum: number;
  /** Of matched, OrderSendAsync itself rejected the close synchronously -- see the EA's own Experts log for the broker error code. */
  submitFailed: number;
  timestamp: number;
}

/**
 * EA->bridge->app only: what REDUCE_POSITION actually did
 * (mt5_ea/BasketManager.mqh's HandleReducePosition). The command's ACK
 * ("Position reduced") only means the request reached the terminal -- it
 * fires the same way whether the leg actually closed or was refused/skipped
 * outright. This is the real outcome, sent once per REDUCE_POSITION.
 */
export interface ReducePositionResultPayload {
  ticket: number;
  percent: number;
  /**
   * SUBMITTED: queued to the broker via OrderSendAsync.
   * BELOW_MINIMUM: the broker reports no usable SYMBOL_VOLUME_MIN for the symbol.
   * SUBMIT_FAILED: OrderSendAsync itself rejected the close synchronously.
   * NOT_FOUND: the ticket was already closed by the time this ran.
   * REFUSED_SCOPE: outside the Basket Command Scope and not adopted by a rescue.
   */
  status: "SUBMITTED" | "BELOW_MINIMUM" | "SUBMIT_FAILED" | "NOT_FOUND" | "REFUSED_SCOPE";
  timestamp: number;
}

/**
 * EA->bridge->app only: what CLOSE_POSITIONS actually did
 * (mt5_ea/BasketManager.mqh's HandleClosePositions). Not part of
 * MessageType/payloadValidators, and not cached for replay -- it is a
 * point-in-time event, like SCALE_OUT_RESULT.
 *
 * `requested` always equals
 * `submitted + notFound + refusedScope + skippedRescue + submitFailed`.
 */
export interface ClosePositionsResultPayload {
  /** Tickets the command named. */
  requested: number;
  /** Queued to the broker via OrderSendAsync. */
  submitted: number;
  /** Already closed by the time the command ran (e.g. hit its TP) -- never retargeted to another leg. */
  notFound: number;
  /** Outside the Basket Command Scope (IsCommandableMagic). */
  refusedScope: number;
  /** Adopted by a live rescue; skipped so the hedge leg is never left naked (CloseAllPositions's stance). */
  skippedRescue: number;
  /** OrderSendAsync itself rejected the close synchronously -- see the EA's Experts log. */
  submitFailed: number;
  timestamp: number;
}

/**
 * Standing XAUUSD VWAP-fade scalp deploy (see mt5_ea/StrategyZ_VWAP.mqh).
 * Unlike DeployStrategyXPayload this doesn't describe a fixed set of legs --
 * it arms a per-symbol watcher on the EA that keeps evaluating the entry
 * signal on every closed candle until the EA is restarted.
 */
export interface DeployStrategyZVwapPayload {
  deployId: string;
  symbol: string;
  totalRiskPercent: number;
  /** VWAP +/- ATR(14) * this defines the fade band; defaults to the EA's own InpZVwapDefaultAtrMultiplier when omitted. */
  atrMultiplier?: number;
  /** Force-closes at market if still open after this many closed candles with no TP fill; defaults to the EA's own InpZVwapDefaultTimeExitCandles when omitted. */
  timeExitCandles?: number;
  /**
   * Opt-in Chandelier ATR trailing stop for this deploy's positions (see
   * mt5_ea's UpdateChandelierTrail). Armed per deploy, not per leg: a grid
   * with one or two legs filled trails exactly those, immediately, without
   * waiting for the rest of the ladder. ATR period/multiplier/timeframe are
   * EA inputs rather than per-deploy fields.
   */
  trailingStop?: boolean;
}

/**
 * Standing night-session mean-reversion scalp deploy (see
 * mt5_ea/StrategyN_NightScalp.mqh). Like DeployStrategyZVwapPayload it arms
 * a per-symbol watcher rather than a fixed set of legs, but the EA persists
 * it across restarts -- it only ends on STOP_STRATEGY_DEPLOY. Every optional
 * field is optional so an older app can deploy with the required three; the
 * EA falls back to its own InpNs* default for each one omitted.
 */
export interface DeployStrategyNNightScalpPayload {
  deployId: string;
  symbol: string;
  /** Per-trade risk, % of balance. Capped at 5 (tighter than Z) because a night scalper fires repeatedly. */
  totalRiskPercent: number;
  /** Signal timeframe; scalping timeframes only. */
  timeframe?: "M1" | "M5" | "M15";
  /** GMT session window, start inclusive / end exclusive; may wrap past midnight. */
  sessionStartHourGmt?: number;
  sessionEndHourGmt?: number;
  /** No new entry above this spread. Fails closed: an unreadable spread blocks entry. */
  maxSpreadPips?: number;
  takeProfitPips?: number;
  /** Hard broker-side SL = ATR(14) on the signal timeframe * this. */
  stopLossAtrMult?: number;
  maxTradesPerSession?: number;
  /** Entries only while ADX(14) is below this (the market is ranging). */
  adxMax?: number;
  /** Opt-in Chandelier ATR trailing stop, same as DeployStrategyZVwapPayload's. */
  trailingStop?: boolean;
}

/**
 * Standing D1-trend / H4-pullback swing deploy (see
 * mt5_ea/StrategyS_Swing.mqh). One position at a time, held for days;
 * persisted on the EA across restarts until STOP_STRATEGY_DEPLOY. Optional
 * fields fall back to the EA's own InpSw* defaults.
 */
export interface DeployStrategySSwingPayload {
  deployId: string;
  symbol: string;
  /** Per-trade risk, % of balance. */
  totalRiskPercent: number;
  /** TP distance = SL distance * this. */
  rewardRiskRatio?: number;
  /** SL distance floor = H4 ATR(14) * this. */
  atrSlMultiplier?: number;
  /** Entries only while D1 ADX(14) >= this (a real trend exists). */
  adxMin?: number;
  /** Time exit: force-close a position open this many days. */
  maxHoldDays?: number;
  /** Opt-in Chandelier ATR trailing stop, same as DeployStrategyZVwapPayload's. */
  trailingStop?: boolean;
}

/**
 * Ends a standing Strategy N or Strategy S deploy by deployId. Z VWAP and
 * Grid deploys are untouched (the EA rejects an unknown id).
 * `closePositions` defaults to false: stopping a strategy must never close
 * a trade the trader didn't explicitly ask to close -- the open position
 * otherwise keeps its broker-side SL/TP.
 */
export interface StopStrategyDeployPayload {
  deployId: string;
  closePositions?: boolean;
}

/**
 * EA->bridge->app only (StrategyS_Swing.mqh's SendStrategyDeploysStatus),
 * not app-originated -- not part of MessageType/payloadValidators, same as
 * AutoStrategyStatusPayload. Current state, not an event: the full list of
 * standing Strategy N/S deploys, sent on the EA's status cadence and
 * immediately on every deploy/stop. The bridge caches the latest one per
 * account_id and replays it to newly connecting clients so the app's
 * "Active strategy deploys" card is right immediately. Deliberately carries
 * no ticket -- a ticket means nothing on another terminal.
 */
export interface StrategyDeploysStatusPayload {
  deploys: StrategyDeployStatusEntry[];
  timestamp: number;
}

export interface StrategyDeployStatusEntry {
  deployId: string;
  strategy: "NIGHT_SCALP" | "SWING";
  symbol: string;
  /**
   * IDLE: watching for a signal. IN_POSITION: its one position is open.
   * OUT_OF_SESSION: Strategy N outside its GMT window. BLOCKED: a gate is
   * refusing entries (spread, emergency halt, AutoTrading off, Friday
   * cutoff) -- see `lastReason`.
   */
  state: "IDLE" | "IN_POSITION" | "OUT_OF_SESSION" | "BLOCKED";
  /** Entries opened in the current session (N) or current server day (S). */
  tradesToday: number;
  /** Short human-readable reason for the latest BLOCKED/skip. Optional: absent while nothing has blocked. */
  lastReason?: string;
}

/**
 * A Zone: a Buy or Sell price band on one symbol. The EA places an
 * equal-risk ladder of broker LIMIT orders inside it at once, every leg
 * sharing `stopLoss` / `takeProfit` (see mt5_ea/TradeZones.mqh and
 * deployTradeZone.schema.ts). Persisted on the EA across restarts.
 */
export interface DeployTradeZonePayload {
  zoneId: string;
  symbol: string;
  direction: "BUY_ZONE" | "SELL_ZONE";
  lowerPrice: number;
  upperPrice: number;
  /** Required: strictly beyond the far edge (below `lowerPrice` for a BUY_ZONE, above `upperPrice` for a SELL_ZONE). */
  stopLoss: number;
  /** Required: beyond the near edge on the profit side. */
  takeProfit: number;
  /** % of balance lost if one whole ladder hits the stop. */
  totalRiskPercent: number;
  /** Absent = EA default (3). */
  tranches?: number;
  /** Absent = 0. After a TP close the EA re-places the same ladder this many times; a stop-loss ends the zone. */
  reentries?: number;
  /** Absent = false. Notification only; never changes what is sent. */
  alert?: boolean;
  approachPips?: number;
  /** Epoch ms. */
  expiresAt?: number;
  startPaused?: boolean;
}

export interface PauseTradeZonePayload {
  zoneId: string;
}

export interface ResumeTradeZonePayload {
  zoneId: string;
}

export interface RemoveTradeZonePayload {
  zoneId: string;
  /** Default false: removing a zone never closes a position the trader did not ask to close. */
  closePositions?: boolean;
}

/**
 * EA->bridge->app only (mt5_ea/TradeZones.mqh's SendTradeZonesStatus), not
 * app-originated -- not part of MessageType/payloadValidators. Current
 * state, not an event: the full list of zones, sent on change, on a fast
 * cadence while any zone is near price or live, and ON EVERY CONNECT even
 * when empty. The bridge caches the latest one per account and replays it to
 * newly connecting clients, and treats its presence as the "this EA supports
 * Zones" capability (an older EA never sends it, so zone commands fail closed
 * with EA_CAPABILITY_MISSING). Deliberately carries no ticket.
 */
export interface TradeZonesStatusPayload {
  zones: TradeZoneStatusEntry[];
  timestamp: number;
}

export interface TradeZoneStatusEntry {
  zoneId: string;
  /** Broker spelling, like BASKET_STATUS. */
  symbol: string;
  direction: "BUY_ZONE" | "SELL_ZONE";
  lowerPrice: number;
  upperPrice: number;
  /**
   * PENDING: limits resting. APPROACHING: PENDING and price is within
   * `approachPips` of the near edge (display and alert only). ACTIVE: at least one leg filled. PAUSED,
   * REMOVING (removed, waiting to go flat), EXPIRED, CANCELLED (its limits
   * were cancelled elsewhere), DONE. Unknown strings must be tolerated.
   */
  state: string;
  /** Short human-readable reason for PAUSED / DONE / CANCELLED. Absent while there is nothing to say. */
  lastReason?: string;
  /** Pips from the market to the near edge; 0 when at or inside it. */
  distancePips: number;
  tranchesPlanned: number;
  tranchesFilled: number;
  openVolume: number;
  /** Volume-weighted entry. Absent unless openVolume > 0. */
  avgEntry?: number;
  /** The live SL of the zone's legs when it has any, else the configured one. */
  stopLoss: number;
  takeProfit: number;
  totalRiskPercent: number;
  floatingPnl: number;
  alert: boolean;
  reentries: number;
  reentriesUsed: number;
}

export interface CancelPendingsPayload {}

export interface CloseAllPayload {}

export interface NukeAllPayload {}

export interface SetBasketTargetPayload {
  enabled: boolean;
  targetMoney?: number;
}

export interface SetBasketEquityTrailPayload {
  enabled: boolean;
  trailMoney?: number;
}

/** Arms/disarms Symbol Breakeven Auto-Close for one symbol -- see setSymbolBreakevenClose.schema.ts. */
export interface SetSymbolBreakevenClosePayload {
  symbol: string;
  enabled: boolean;
  flatFloor?: number;
  spreadMult?: number;
  pctOfPrice?: number;
  /** User's own $ profit target for this symbol; effective trigger is max(this, the buffer). 0/absent = buffer-only. */
  targetProfitMoney?: number;
}

/** Arms/disarms Symbol Breakeven SL-Lock for one symbol -- see setSymbolBreakevenLock.schema.ts. */
export interface SetSymbolBreakevenLockPayload {
  symbol: string;
  enabled: boolean;
  thresholdMoney?: number;
}

export interface ScaleOutPayload {
  percent: number;
}

/** Partially closes one named position -- see reducePosition.schema.ts. */
export interface ReducePositionPayload {
  ticket: number;
  percent: number;
}

/** Fully closes an explicit list of positions -- see closePositions.schema.ts. */
export interface ClosePositionsPayload {
  tickets: number[];
  reason?: string;
}

export type RescueMode = "ARM" | "RELEASE" | "FLATTEN_HEDGE" | "FLATTEN_BOTH";

/**
 * Arms or ends a Rescue Hedge -- see rescueHedge.schema.ts for what the
 * feature actually does and, importantly, what it does not.
 *
 * There is deliberately no `side` and no `volume`: both are derived EA-side
 * from the host position, so no wire message can ask the EA to add to the
 * losing side or to open a hedge larger than the position it protects.
 */
export interface RescueHedgePayload {
  mode: RescueMode;
  ticket: number;
  rescueId?: string;
  hedgeRatio?: number;
  /** Stop distance per hedge leg, in the symbol's own quote currency -- a distance, never a price. */
  hedgeSlDistance?: number;
  /** @deprecated Alias for `hedgeSlDistance`, accepted for one release. See rescueHedge.schema.ts. */
  hedgeSlUsd?: number;
  /** Profit FLOOR that arms the give-back ratchet, not a take-profit. Absent/0 = trail-only harvesting. */
  harvestMoney?: number;
  /** Percent of the hedge's peak profit that, once given back, banks it -- never below `harvestMoney`. */
  harvestGiveBackPct?: number;
  /** Spend banked profit permanently retiring host volume. REALIZES a slice of the loss; off unless asked for. */
  deleverage?: boolean;
  /** Percent of each banked harvest spent shaving; the rest is reserved as realized equity. */
  deleverageReinvestPct?: number;
  netTargetMoney?: number;
  maxCycles?: number;
  abortLossMoney?: number;
}

export type RescueState = "IDLE" | "ARMED" | "HEDGING" | "FROZEN" | "CLOSING" | "ABORTED" | "DONE";

/** One running rescue, as reported by RESCUE_STATUS. */
export interface RescueEntry {
  rescueId: string;
  hostTicket: number;
  /** 0 when no hedge is currently live. */
  hedgeTicket: number;
  symbol: string;
  state: RescueState;
  hostIsBuy: boolean;
  hostVolume: number;
  hedgeVolume: number;
  /** Realized P&L banked from closed hedge legs so far, costs included. */
  bankedProfit: number;
  /**
   * The commission and swap inside `bankedProfit`, reported separately so
   * the carry the rescue is paying stays visible rather than netted into a
   * single number that only ever looks like progress. Negative or zero.
   */
  bankedCost: number;
  /**
   * Realized P&L booked on the HOST: deleverage shaves plus any hand
   * partial-close. Negative while shaving, because a shave converts floating
   * loss into realized loss -- that is what makes the position smaller.
   *
   * `net` counts it, which is why a shave moves `net` by roughly zero
   * instead of appearing as free progress.
   */
  realizedHostPnl: number;
  hostFloating: number;
  hedgeFloating: number;
  /** bankedProfit + realizedHostPnl + hostFloating + hedgeFloating -- the number the exit and abort both judge. */
  net: number;
  /** What `net` was when the rescue was armed, so progress is visible rather than implied. */
  baselineNet: number;
  netTarget: number;
  cycles: number;
  maxCycles: number;
  hedgesOpened: number;
  /** High-water floating profit of the LIVE hedge leg; 0 when none is open. */
  hedgePeak: number;
  /** Whether `hedgePeak` has cleared `harvestMoney`, i.e. the give-back ratchet is live. */
  harvestArmed: boolean;
  /** Banked cash not yet spent on a shave, because it does not buy a whole lot step yet. */
  creditBuffer: number;
  /** Lots permanently retired off the host by deleveraging. */
  shavedVolume: number;
  /** Cash those shaves converted from floating loss into realized loss. */
  lossRealized: number;
}

/**
 * EA->bridge->app only (RescueHedge.mqh's SendRescueStatus), not
 * app-originated -- not part of MessageType/payloadValidators, same as
 * BasketStatusPayload.
 */
export interface RescueStatusPayload {
  rescues: RescueEntry[];
  hedgingSupported: boolean;
  timestamp: number;
}

/** EA->bridge->app only: a RESCUE_HEDGE the EA refused, with the reason. */
export interface RescueRejectedPayload {
  rescueId: string;
  ticket: number;
  reason: string;
  timestamp: number;
}

/**
 * EA->bridge->app only: a one-shot terminal frame for a rescue that just
 * ended (mt5_ea/RescueHedge.mqh's SendRescueEnded, called from RescueFinish).
 *
 * RESCUE_STATUS cannot carry this itself: RescueFinish sets `active = false`
 * before calling it, and its builder skips inactive slots, so the rescue
 * that just ended simply vanishes from `rescues` rather than appearing once
 * with its outcome. Without this frame, TARGET_REACHED ("it worked") and
 * LOSS_LIMIT ("it gave up") are indistinguishable on the phone.
 */
export interface RescueEndedPayload {
  rescueId: string;
  hostTicket: number;
  state: "DONE" | "ABORTED";
  endReason:
    | "TARGET_REACHED"
    | "LOSS_LIMIT"
    | "HOST_CLOSED"
    | "HOST_CHANGED"
    | "SUBMIT_FAILED"
    | "CLOSE_TIMEOUT"
    | "KILL_SWITCH"
    | "USER"
    | "BUDGET_SPENT"
    | "NONE";
  /** The hedge's realized P&L at the moment the rescue ended. */
  realizedPnl: number;
  cycles: number;
  hedgesOpened: number;
  timestamp: number;
}

/**
 * One running Profit Cycle, as reported by PROFIT_CYCLE_STATUS
 * (mt5_ea/ProfitCycle.mqh's SendProfitCycleStatus).
 *
 * EA->bridge->app only, so like RESCUE_STATUS and BASKET_STATUS this is a
 * type and nothing else: no schema, no entry in payloadValidators, no
 * envelope enum member. Nothing sends it upstream.
 */
export interface ProfitCycleEntry {
  cycleId: string;
  /** The losing position being shaved. */
  targetTicket: number;
  symbol: string;
  state: "IDLE" | "RUNNING" | "STOPPING" | "DONE" | "ABORTED";
  targetIsBuy: boolean;
  /** Volume when the cycle started -- the denominator for "shaved X of Y". */
  targetVolumeAtStart: number;
  targetVolumeNow: number;
  /** Lots closed off the target so far. */
  shavedVolume: number;
  /** Cash those closes converted from floating loss into realized loss. */
  lossRealized: number;
  /** Cumulative scalp P&L: wins AND losses, commission and swap included. */
  scalpPnl: number;
  /**
   * `scalpPnl - lossRealized`. THE number this feature must be judged by,
   * and reported as its own field rather than left for the app to derive.
   *
   * Shaved volume alone reads as progress even while the account goes
   * backwards -- a cycle whose scalps lose money still accumulates
   * shavedVolume from its wins. Any UI showing one must show this too.
   */
  netCashEffect: number;
  /** Post-ratio cash held back because it does not yet buy a whole lot step. */
  creditBuffer: number;
  /** The withheld remainder of each scalp, cumulative -- a real equity gain. */
  equityBuffer: number;
  scalpsOpened: number;
  scalpsWon: number;
  scalpsLost: number;
  openScalps: number;
  /** Snapshotted at START, so it is what THIS cycle is really using. */
  reinvestmentRatio: number;
  /** 0 means no automatic abort, and the app must say so rather than imply one. */
  maxScalpLossMoney: number;
  /**
   * Why ProfitCycleEvaluate isn't opening a scalp right now -- ADX blocking
   * entry, the kill-switch, M5 history/ATR not loaded yet, or the broker
   * minimum volume. Null when nothing is blocking entry. Free text, same as
   * the rejection payloads: no machine-readable code, display only.
   *
   * Without this, a stalled cycle reads as `RUNNING · 0 scalps open · Net
   * so far 0.00` indefinitely, with the real reason going only to the VPS
   * log.
   */
  stallReason: string | null;
}

/** EA->bridge->app only. Same cadence as RESCUE_STATUS, plus every state change. */
export interface ProfitCycleStatusPayload {
  cycles: ProfitCycleEntry[];
  /** Whether this account can hold opposite positions at all. */
  hedgingSupported: boolean;
  timestamp: number;
}

/** EA->bridge->app only: a START_PROFIT_CYCLE the EA refused, with the reason. */
export interface ProfitCycleRejectedPayload {
  cycleId: string;
  ticket: number;
  reason: string;
  timestamp: number;
}

/**
 * EA->bridge->app only: a one-shot terminal frame for a Profit Cycle that
 * just ended (mt5_ea/ProfitCycle.mqh's SendProfitCycleEnded, called from
 * ProfitCycleFinish). Same reasoning as RescueEndedPayload: ProfitCycleFinish
 * sets `active = false` before calling SendProfitCycleStatus(), whose
 * builder skips inactive slots, so DONE/ABORTED are otherwise unreachable on
 * the wire and a finished cycle just vanishes from `cycles`.
 */
export interface ProfitCycleEndedPayload {
  cycleId: string;
  targetTicket: number;
  state: "DONE" | "ABORTED";
  endReason: "TARGET_CLEARED" | "TARGET_VANISHED" | "SCALP_LOSS_LIMIT" | "USER" | "KILL_SWITCH" | "NONE";
  shavedVolume: number;
  netCashEffect: number;
  scalpsOpened: number;
  scalpsWon: number;
  scalpsLost: number;
  timestamp: number;
}

/**
 * The EA's Rescue Hedge tuning, as it is actually running.
 *
 * Reported in full -- including the values that cannot be changed over the
 * wire -- so the app shows the complete effective configuration rather than
 * only the parts it happens to control. `SetEaConfigPayload` below is the
 * narrower settable subset.
 */
export interface EaRescueConfigValues {
  // Settable (see setEaConfig.schema.ts).
  maxConcurrent: number;
  defaultHedgeRatio: number;
  defaultHedgeSlDistance: number;
  defaultHarvest: number;
  defaultHarvestGiveBackPct: number;
  defaultDeleverage: boolean;
  defaultDeleverageReinvestPct: number;
  rehedgeUsd: number;
  maxCyclesCeiling: number;
  maxHedgesCeiling: number;
  maxLossMoney: number;
  // Reported read-only -- compile/restart only. See setEaConfig.schema.ts
  // for why each of these is deliberately not settable.
  maxMarginFraction: number;
  minSlSpreadMult: number;
  submitTimeoutMs: number;
  closeTimeoutSec: number;
  maxFailedSubmits: number;
  magicOffset: number;
  adoptForeignMagic: boolean;
}

/** The inclusive bound the EA re-clamps one field against. */
export interface EaConfigBound {
  min: number;
  max: number;
}

/**
 * The Grid Breakeven Lock's tuning, as the EA is actually running it
 * (StrategyXGrid.mqh's GridBreakevenUpdate). Scoped to Strategy X grid legs
 * -- see setEaConfig.schema.ts's `gridBreakeven` for why that scope, and why
 * all three values are safe to apply live.
 */
export interface EaGridBreakevenConfigValues {
  enabled: boolean;
  /** Per-leg profit in points that moves that leg to its own breakeven; 0 = off. */
  triggerPoints: number;
  /** The same trigger in account currency (P&L + swap + commission); 0 = off. */
  triggerMoney: number;
}

/**
 * Which positions a basket COMMAND may write to (BridgeEA.mq5's
 * IsCommandableMagic). Both false is the default and reproduces the behaviour
 * every basket command had before this group existed: EA-owned positions only.
 * See setEaConfig.schema.ts's `basketScope` for what stays out of scope
 * regardless, and why.
 */
export interface EaBasketScopeConfigValues {
  /** Act on positions opened by hand in the terminal (magic 0). */
  includeManual: boolean;
  /** Also act on ANOTHER EA's positions. The EA refuses this unless `includeManual` is on too. */
  includeForeign: boolean;
}

/**
 * Global Basket Breakeven's arming threshold (BridgeEA.mq5's
 * GlobalBreakevenManager). The on/off switch stays on SET_GLOBAL_BREAKEVEN --
 * only the money threshold lives here.
 */
export interface EaGlobalBreakevenConfigValues {
  /** Total in-scope basket floating profit that arms the breakeven lock. Always > 0. */
  thresholdMoney: number;
}

/**
 * Trail Past Breakeven's runtime state (BridgeEA.mq5's GlobalBreakevenManager
 * trail). Unlike `globalBreakeven`, the switch IS here: the trail's on/off is
 * persisted with the rest of this group, and SET_GLOBAL_BREAKEVEN_TRAIL (the
 * Dashboard's quick toggle) writes the same state.
 */
export interface EaGlobalBreakevenTrailConfigValues {
  enabled: boolean;
  /** Minimum SL improvement, in pips, before the trail moves a stop again. */
  stepPips: number;
  /** Extra pips between price and the trailed stop, on top of the fee offset. 0 = the original tight trail. */
  distancePips: number;
  coverage: BreakevenTrailCoverage;
}

/**
 * The account-level equity kill-switch's runtime state (BridgeEA.mq5's
 * CheckEquityKillSwitch).
 */
export interface EaKillSwitchConfigValues {
  /** Equity floor as a percent of peak equity. Clamped EA-side. */
  maxDrawdownPercent: number;
  /**
   * Whether a trip freezes each owned position with an opposite-side hedge
   * rather than closing it. Only honoured on a HEDGING-mode account.
   */
  preferHedgeOnTrip: boolean;
}

/** Manual Risk Guard's runtime state (mt5_ea/ManualRiskGuard.mqh). */
export interface EaManualRiskGuardConfigValues {
  enabled: boolean;
  /** Budget per symbol + side group, percent of balance. */
  riskPercent: number;
  /**
   * Whether this guard's stops are held in the EA (virtual) rather than at
   * the broker. Absent from an EA build older than the per-guard switch --
   * the app reads that as "not settable" (it is also missing from `settable`).
   */
  virtual?: boolean;
}

/** Manual TP Guard's runtime state (mt5_ea/ManualTpGuard.mqh). */
export interface EaManualTpGuardConfigValues {
  enabled: boolean;
  /** Which of `pips` / `money` sets the TP. Both are kept so a mode switch loses neither. */
  mode: "PIPS" | "MONEY";
  /** Pip distance from the group's average entry. */
  pips: number;
  /** Group profit target, account currency. */
  money: number;
  /** Whether this guard's TPs are held in the EA (virtual); absent on an older EA build. */
  virtual?: boolean;
}

/**
 * Virtual SL/TP's runtime state (mt5_ea/VirtualSlTp.mqh). While `enabled`, the
 * stop loss / take profit of hand-opened positions and of app-placed tranche
 * legs is held inside the EA instead of on the broker's server: nothing shows
 * on the MT5 chart, and every trail / breakeven / guard move is a memory write
 * rather than a trade-server modify request. The EA closes the position itself
 * when price reaches the level.
 *
 * Only the CREATION of new virtual levels follows `enabled`. A level already
 * held keeps being enforced after the switch goes off, so turning it off never
 * strips protection from an open trade.
 *
 * The trade-off the app must say plainly: with no broker-side stop, a position
 * has no stop at all while the MT5 terminal / VPS is down, and a virtual stop
 * fills at market (slippage can exceed a resting broker stop's in a gap).
 */
export interface VirtualSlTpConfigValues {
  enabled: boolean;
}

/**
 * The three terms of Symbol Breakeven Auto-Close's trigger buffer
 * (BasketManager.mqh's ComputeSymbolCloseBuffer, which returns
 * `max(flatFloor, spreadCost, pctCost)`).
 *
 * Reported so the app can show what a symbol has to clear BEFORE it is armed.
 * Until this group existed the figure appeared only after arming, via
 * BASKET_STATUS's live buffer -- and `pctOfPrice` is the term that matters:
 * at its 0.001 default the buffer is 0.1% of the symbol's notional, which on
 * any sizeable basket dwarfs the `flatFloor` a trader would assume applies.
 */
export interface EaSymbolBreakevenDefaultsValues {
  /** Account-currency floor the buffer never falls below. */
  flatFloor: number;
  /** Multiplier on the live cost of crossing the spread across every leg. */
  spreadMult: number;
  /** Fraction of each leg's own entry price, e.g. 0.001 for 0.10%. */
  pctOfPrice: number;
}

/**
 * EA->bridge->app only (RescueHedge.mqh's SendEaConfig), not app-originated
 * -- not part of MessageType/payloadValidators, same as RescueStatusPayload.
 *
 * Sent as part of the connect handshake and again after every accepted
 * SET_EA_CONFIG, so the app never has to guess what the EA is running.
 */
export interface EaConfigPayload {
  rescue: {
    /** What the EA is running right now. */
    effective: EaRescueConfigValues;
    /**
     * The OnInit-clamped values from MT5's Inputs dialog. Where this differs
     * from `effective`, a runtime override is in force -- which is exactly
     * what the app labels as overridden.
     */
    seed: EaRescueConfigValues;
    /** Authoritative list of `effective` keys this EA build will accept a change to. */
    settable: string[];
    /**
     * Per-field clamp bounds, so the app validates against the EA's real
     * limits rather than a hardcoded copy that can drift out of step.
     */
    bounds: Record<string, EaConfigBound>;
  };
  /**
   * The account-level equity kill-switch, same effective/seed/settable/bounds
   * shape as `rescue`. Optional for the same reason the groups below it are.
   */
  killSwitch?: {
    effective: EaKillSwitchConfigValues;
    seed: EaKillSwitchConfigValues;
    settable: string[];
    bounds: Record<string, EaConfigBound>;
  };
  /**
   * Grid Breakeven Lock tuning, same effective/seed/settable/bounds shape as
   * `rescue`. Optional: an EA build older than the feature omits it, and the
   * app degrades that to "not reported" rather than showing a confident off.
   * `enabled` appears in `settable` but never in `bounds` -- a bool has no
   * range, and a {min:0,max:1} would have the app render a slider for a
   * switch (same treatment as `rescue`'s defaultDeleverage).
   */
  gridBreakeven?: {
    effective: EaGridBreakevenConfigValues;
    seed: EaGridBreakevenConfigValues;
    settable: string[];
    bounds: Record<string, EaConfigBound>;
  };
  /**
   * Basket Command Scope, same effective/seed/settable/bounds shape. Optional
   * for the same reason as `gridBreakeven`: an older EA omits it, and the app
   * must read that as "not reported" rather than as a confident "off" -- though
   * off IS what such a build does, since it has no scope to widen.
   *
   * Both fields are bools, so `bounds` is always empty here (see
   * `gridBreakeven`'s note on why a bool gets no {min,max}).
   */
  basketScope?: {
    effective: EaBasketScopeConfigValues;
    seed: EaBasketScopeConfigValues;
    settable: string[];
    bounds: Record<string, EaConfigBound>;
  };
  /** Global Basket Breakeven's threshold, same shape. `thresholdMoney` does carry bounds. */
  globalBreakeven?: {
    effective: EaGlobalBreakevenConfigValues;
    seed: EaGlobalBreakevenConfigValues;
    settable: string[];
    bounds: Record<string, EaConfigBound>;
  };
  /**
   * Trail Past Breakeven, same shape. Optional: an EA build older than 3.90
   * omits it, and the app reads that as "this EA can't keep trail settings
   * yet" -- its Dashboard toggle still works through SET_GLOBAL_BREAKEVEN_TRAIL.
   * `stepPips` and `distancePips` carry bounds; `enabled` and `coverage` do not.
   */
  globalBreakevenTrail?: {
    effective: EaGlobalBreakevenTrailConfigValues;
    seed: EaGlobalBreakevenTrailConfigValues;
    settable: string[];
    bounds: Record<string, EaConfigBound>;
  };
  /**
   * Manual Risk Guard (automatic SL on hand-opened positions), same
   * effective/seed/settable/bounds shape. Optional: an EA build older than the
   * feature omits it, and the app reads that as "this EA can't do it yet".
   */
  manualRiskGuard?: {
    effective: EaManualRiskGuardConfigValues;
    seed: EaManualRiskGuardConfigValues;
    settable: string[];
    bounds: Record<string, EaConfigBound>;
  };
  /**
   * Manual TP Guard (automatic TP on hand-opened positions), same shape and
   * the same "absent = this EA can't do it yet" reading as `manualRiskGuard`.
   */
  manualTpGuard?: {
    effective: EaManualTpGuardConfigValues;
    seed: EaManualTpGuardConfigValues;
    settable: string[];
    bounds: Record<string, EaConfigBound>;
  };
  /**
   * Close on Reversal (mt5_ea/ReversalGuard.mqh), same shape and the same
   * "absent = this EA can't do it yet" reading as `manualTpGuard`.
   */
  reversalGuard?: {
    effective: EaReversalGuardConfigValues;
    seed: EaReversalGuardConfigValues;
    settable: string[];
    bounds: Record<string, EaConfigBound>;
  };
  /**
   * Virtual SL/TP (see [VirtualSlTpConfigValues]), same effective/seed shape
   * and the same "absent = this EA can't do it yet" reading as
   * `manualTpGuard`. Never carries bounds: the only field is a switch.
   */
  virtualSlTp?: {
    effective: VirtualSlTpConfigValues;
    seed: VirtualSlTpConfigValues;
    settable: string[];
    bounds: Record<string, EaConfigBound>;
  };
  /**
   * Symbol Breakeven Auto-Close's buffer terms. Deliberately NOT the
   * effective/seed shape the groups above use: all three are compile/restart
   * inputs with no SET_EA_CONFIG path, so there is no override for a seed to
   * differ from. `settable` is always empty and `bounds` always {}, said
   * explicitly rather than omitted so the app reads "reported, not settable"
   * instead of having to infer it.
   */
  symbolBreakevenDefaults?: {
    values: EaSymbolBreakevenDefaultsValues;
    settable: string[];
    bounds: Record<string, EaConfigBound>;
  };
  /** How many rescues are running, so the app can say what a change won't affect. */
  activeRescues: number;
  /**
   * True: overrides are persisted EA-side to a JSON file and restored
   * automatically on an EA restart or recompile, rather than reverting to
   * the Inputs dialog. Carried explicitly so the app states the EA's fact
   * rather than assuming it -- an older EA build that predates persistence
   * would still send false here.
   */
  persisted: boolean;
  /** Echoed only when answering a SET_EA_CONFIG, so the app can settle that specific write. */
  requestId?: string;
  /** Any value the EA did not honour verbatim, e.g. "maxCyclesCeiling 40 clamped to 20". */
  notes?: string[];
  timestamp: number;
}

/**
 * Runtime override of the EA's tuning. Every field optional -- a partial
 * update is the normal case. See setEaConfig.schema.ts for what is
 * deliberately absent and why.
 *
 * Every GROUP is optional too, matching the schema's `anyOf`: a write may
 * carry any one of them alone. (`rescue` was previously typed as required
 * and `killSwitch` was missing entirely, which had drifted from the schema
 * -- nothing validates against this interface at runtime, the JSON Schema
 * does, so the drift was inert but misleading.)
 */
export interface SetEaConfigPayload {
  requestId?: string;
  rescue?: {
    maxConcurrent?: number;
    defaultHedgeRatio?: number;
    defaultHedgeSlDistance?: number;
    /** @deprecated Alias for `defaultHedgeSlDistance`, accepted for one release. */
    defaultHedgeSlUsd?: number;
    defaultHarvest?: number;
    defaultHarvestGiveBackPct?: number;
    defaultDeleverage?: boolean;
    defaultDeleverageReinvestPct?: number;
    rehedgeUsd?: number;
    maxCyclesCeiling?: number;
    maxHedgesCeiling?: number;
    maxLossMoney?: number;
  };
  killSwitch?: {
    maxDrawdownPercent?: number;
    preferHedgeOnTrip?: boolean;
  };
  gridBreakeven?: {
    enabled?: boolean;
    triggerPoints?: number;
    triggerMoney?: number;
  };
  basketScope?: {
    includeManual?: boolean;
    includeForeign?: boolean;
  };
  globalBreakeven?: {
    thresholdMoney?: number;
  };
  globalBreakevenTrail?: {
    enabled?: boolean;
    stepPips?: number;
    distancePips?: number;
    coverage?: BreakevenTrailCoverage;
  };
  manualRiskGuard?: {
    enabled?: boolean;
    riskPercent?: number;
    virtual?: boolean;
  };
  manualTpGuard?: {
    enabled?: boolean;
    mode?: "PIPS" | "MONEY";
    pips?: number;
    money?: number;
    virtual?: boolean;
  };
  reversalGuard?: Partial<EaReversalGuardConfigValues>;
  virtualSlTp?: {
    enabled?: boolean;
  };
}

/** Close on Reversal's settings -- see setEaConfig.schema.ts's `reversalGuard`. */
export interface EaReversalGuardConfigValues {
  enabled: boolean;
  armMoney: number;
  givebackPercent: number;
  lockMoney: number;
  candleSignal: boolean;
  timeframe: "M1" | "M5" | "M15";
  minBodyPoints: number;
}

export interface SetTimeExitRulePayload {
  enabled: boolean;
  maxMinutesOpen?: number;
}

/**
 * Granular TP/SL modification, one of three mutually exclusive scopes:
 *   - `ticket` set: one position, absolute `sl`/`tp` price.
 *   - `orderId` set: every leg of one grid deploy or tranche group,
 *     absolute `sl`/`tp` price (a group's legs share one symbol).
 *   - neither set: every position this EA owns, `slPips`/`tpPips` distance
 *     from each position's OWN entry price -- an absolute price can't
 *     generalize across positions on different symbols/directions.
 * `ticket` and `orderId` are never both set (enforced by the schema's
 * `not`); which pair of fields (`sl`/`tp` vs `slPips`/`tpPips`) applies is
 * enforced by the EA, not this schema, matching how e.g. SET_BASKET_TARGET's
 * "enabling requires a positive targetMoney" cross-field rule is EA-side.
 */
export interface ModifySlTpPayload {
  ticket?: number;
  orderId?: string;
  sl?: number;
  tp?: number;
  slPips?: number;
  tpPips?: number;
  /** Money mode: amount each targeted position loses at its SL / makes at its TP (its own lots). */
  slMoney?: number;
  tpMoney?: number;
  /** How `sl`/`tp` are read: absolute prices, a pips distance, or (with slMoney/tpMoney) a money amount. */
  mode?: "pips" | "price" | "money";
  /** Batches across the symbol (with `ticket`) or the whole account (without). */
  applyToAll?: boolean;
  /**
   * Narrows an `applyToAll` batch to one side. Omitted = both sides.
   *
   * Matters on a hedging account, where a pair can hold buys and sells at
   * once: one absolute stop price cannot be valid for both, since a level
   * that protects a long is already breached for a short.
   */
  direction?: "BUY" | "SELL";
  /**
   * What `slMoney`/`tpMoney` are measured against. Omitted = "perPosition"
   * (each position at its own lots/entry -- what money mode always meant).
   * "combined" = one shared price for the whole `applyToAll` + `direction`
   * batch, from the volume-weighted average entry, so the side loses/makes
   * the amount IN TOTAL. Optional so an older EA build keeps parsing; that
   * build ignores it and falls back to per-position.
   */
  moneyBasis?: "perPosition" | "combined";
  /**
   * Which side of the entry `slMoney` puts the stop on. Omitted = "loss" (the
   * amount lost at the SL). "profit" = the amount still made at the SL, i.e. a
   * profit-locking stop. `slMoney` stays a positive magnitude either way.
   */
  slMoneySide?: "loss" | "profit";
}

/**
 * One rung of a [SetTpLadderPayload] ladder -- see that interface's own doc
 * comment for the mechanism. Exactly one of `price`/`pips` is meaningful,
 * chosen by the payload's own `mode`, same split ModifySlTpPayload's
 * sl/slPips pair uses.
 */
export interface TpLadderLevel {
  price?: number;
  pips?: number;
  /** Share of the remaining volume this level closes, independent of every other level -- they need not sum to 100. */
  percent: number;
}

/**
 * Arms (or, with an empty `levels`, clears) a Take-Profit Ladder for one
 * hand-opened side. See setTpLadder.schema.ts for the full design rationale
 * (why this is EA-side price-watching rather than a second broker order,
 * why it works on netting accounts, and its honest not-broker-guaranteed
 * limit).
 *
 * `ticket` identifies the symbol; every commandable leg on that symbol
 * matching `direction` is swept -- the same "one ticket names the
 * symbol/side group" convention ModifySlTpPayload's applyToAll+direction
 * scope already uses. There is no separate applyToAll flag because this
 * command always means that scope, and no orderId scope because a grid
 * deploy already has its own tp1/tp2/tp3 ladder via MODIFY_GRID.
 *
 * `levels` is always the FULL desired ladder, never a delta -- sending it
 * replaces whatever was armed before for this scope.
 */
export interface SetTpLadderPayload {
  ticket: number;
  direction: "BUY" | "SELL";
  /** How each level's `price`/`pips` is read. Defaults to "price" when omitted and a level carries `price`. */
  mode?: "pips" | "price";
  levels: TpLadderLevel[];
}

/**
 * One armed rung of a Take-Profit Ladder, as currently tracked by the EA --
 * see [TpLadderStatus]. `fired` marks a level that has already triggered a
 * partial close, kept in the list (not removed) so the app can still show
 * it struck-through rather than have it silently vanish from the ladder.
 */
export interface TpLadderStatusLevel {
  price: number;
  percent: number;
  fired: boolean;
}

/**
 * One (symbol, direction) side's currently-armed Take-Profit Ladder, as
 * reported live on BASKET_STATUS -- the same "bind the UI to what the EA
 * actually has armed, never local optimistic state" rule
 * SymbolBreakevenCloseStatus already follows, for the same reason: an EA
 * restart forgets every standing rule armed before it, and the app must be
 * able to tell "still armed" from "the arm was lost" rather than assume.
 *
 * NOT part of MessageType/payloadValidators/the envelope enum -- this is
 * EA->bridge->app only, nested inside BasketStatusPayload's own untyped
 * `positions`/broadcast shape the same way symbolBreakevenClose already is.
 */
export interface TpLadderStatus {
  symbol: string;
  direction: "BUY" | "SELL";
  levels: TpLadderStatusLevel[];
}

/**
 * One resting leg's requested new size -- see [ModifyGridPayload.legVolumes].
 * `level` is the leg's 0-based index within its grid, the same index encoded
 * in its magic number (StrategyXGrid.mqh's MagicForGridLevel), and the same
 * one reported on [PendingOrderPayload.level].
 */
export interface GridLegVolume {
  level: number;
  volume: number;
}

/**
 * One resting leg's requested new entry price -- see
 * [ModifyGridPayload.legPrices]. Same `level` addressing as [GridLegVolume].
 */
export interface GridLegPrice {
  level: number;
  price: number;
}

/**
 * Edits a live Strategy X grid in place: the shared outer stop loss, the
 * tp1/tp2/tp3 bucket prices, and/or the volume of individual resting legs.
 * Scoped to one deploy by `orderId` (its deployId) -- never account-wide,
 * never broadcast, same stance as SET_RUNNER_ISOLATION/SET_GRID_RUN_MODE.
 *
 * Deploy-keyed rather than ticket-keyed on purpose: the outer SL belongs to
 * the whole ladder (every leg carries it), and a Dormant/Pending grid has no
 * tickets at all until price reaches its range, so only a deploy-scoped
 * command can reach it. See modifyGrid.schema.ts for the full semantics and
 * for which cross-field rules the EA rather than the schema enforces.
 *
 * Checked against the grid's combined open + pending risk by
 * risk/gridModifyRiskGuard.ts before it is forwarded -- widening a shared
 * stop raises the risk on legs that have ALREADY filled, not just on the
 * resting ones.
 */
export interface ModifyGridPayload {
  orderId: string;
  outerSL?: number;
  /** 0 clears that bucket's take-profit, same "absent == 0" convention DEPLOY_STRATEGY_X uses. */
  tp1?: number;
  tp2?: number;
  tp3?: number;
  legVolumes?: GridLegVolume[];
  /**
   * Re-spacing: new entry prices for resting legs. Optional because an older
   * app build never sends it; an older EA build ignores it (the rest of the
   * command still applies), so the app must not assume a move landed until
   * the next BASKET_STATUS shows the pending order at its new price.
   */
  legPrices?: GridLegPrice[];
}

/**
 * Arms/disarms the EA's per-grid Runner Isolation standing rule: while
 * armed, the grid's worst legs (ranked ascending by floating P&L per lot)
 * are closed as soon as each one's price recovers past its own
 * fee-inclusive breakeven plus a small buffer, while the best legs stay
 * open as runners. Scoped strictly to the one grid named by `orderId` (its
 * deployId) -- never account-wide, never broadcast. The EA auto-disarms
 * the rule when the grid has no open legs left.
 */
export interface SetRunnerIsolationPayload {
  enabled: boolean;
  orderId: string;
}

/**
 * "Let it run": changes how ONE live Scalp Grid cycle is allowed to end,
 * scoped strictly to the grid named by `orderId` (its deployId) -- never
 * account-wide, never broadcast, same stance as SET_RUNNER_ISOLATION.
 *
 * `giveBackEnabled: false` suspends that grid's give-back lock, so the cycle
 * runs on to its own profit target (or the outer SL) instead of banking a
 * percentage off the peak. This is what the trader reaches for when the lock
 * keeps closing cycles for less than they are worth.
 *
 * `trailingStop: true` arms the EA's Chandelier ATR trail for the grid's
 * deployId, so whatever legs are open -- one or two is the common case, and
 * the point -- get a stop that only ever tightens. Together the two fields
 * are "stop banking small give-backs; protect it with a moving stop
 * instead", but they are separate booleans so either can be changed alone.
 *
 * The EA holds this as a flag rather than by rewriting the deploy's
 * gridTrailGiveBackPercent, so re-enabling restores the trader's original
 * percent, and the setting survives a recycle into the next cycle.
 */
export interface SetGridRunModePayload {
  orderId: string;
  giveBackEnabled: boolean;
  trailingStop: boolean;
}

/**
 * Dashboard Auto-Strategy toggle: arms/disarms the EA's autonomous entry
 * logic (Distance-Aware Grid Deployment Guard activation, Strategy Z VWAP
 * signal evaluation, and the Staggered/TWAP Execution Engine's slice
 * queue -- see mt5_ea/BridgeEA.mq5's g_AutoStrategyActive and OnTick). No
 * fields -- the type alone is the command, same as CANCEL_PENDINGS/
 * CLOSE_ALL/NUKE_ALL.
 */
export interface EnableAutoStrategyPayload {}

/**
 * Disarms the same autonomous entry logic ENABLE_AUTO_STRATEGY arms, and
 * has the EA immediately clear any in-flight staggered execution queue
 * (Emergency Cancel -- see StrategyXGrid.mqh's ClearStaggeredQueues).
 */
export interface DisableAutoStrategyPayload {}

/**
 * EA->bridge->app only (BridgeEA.mq5's SendAutoStrategyStatus), not
 * app-originated -- not part of MessageType/payloadValidators, same as
 * EmergencyHaltPayload/MarketRegimePayload above. Fired once per
 * ENABLE_AUTO_STRATEGY/DISABLE_AUTO_STRATEGY the EA actually processes, so
 * the Dashboard toggle reflects the EA's confirmed state rather than just
 * the optimistic click. The bridge caches the latest one per account_id and
 * replays it to newly connecting clients, same as ACCOUNT_INFO/
 * EMERGENCY_HALT.
 */
export interface AutoStrategyStatusPayload {
  active: boolean;
  timestamp: number;
}

/**
 * EA->bridge->app only (BridgeEA.mq5's SendMarketWatchSymbols), not
 * app-originated -- not part of MessageType/payloadValidators, same as
 * TickPayload/MarketRegimePayload above. Every symbol currently in that
 * terminal's Market Watch, exported on each fresh EA connect and whenever
 * the bridge asks with GET_MARKET_WATCH_SYMBOLS. The bridge caches it per
 * account_id (utils/symbolMapper.ts's symbolCatalog) to answer the app's
 * GET_AVAILABLE_SYMBOLS and to translate canonical symbol ids on outgoing
 * commands into whatever this broker actually calls the instrument.
 */
export interface MarketWatchSymbolsPayload {
  symbols: string[];
  /** How many entries this message carries -- equals `total` unless the Market Watch exceeded the EA's export cap. */
  count: number;
  /** SymbolsTotal(true) as the EA saw it, before any truncation. */
  total: number;
  /** True when the Market Watch was larger than the EA's per-message cap and this list is a prefix of it. */
  truncated: boolean;
  timestamp: number;
}

/**
 * What the app actually receives for MARKET_WATCH_SYMBOLS: the EA's own
 * payload plus `entries`, which pairs every broker name with its canonical
 * id. Added by the bridge (wsServer.ts's enrichMarketWatch) rather than
 * shipped by the EA so the normalization rules live in exactly one place --
 * utils/symbolMapper.ts -- instead of being reimplemented in MQL5 and Dart.
 */
export interface MarketWatchSymbolsBroadcast extends MarketWatchSymbolsPayload {
  entries: { broker: string; canonical: string }[];
}

/**
 * App->bridge only, answered by the bridge itself out of its symbol catalog
 * -- never forwarded to the EA (relay.ts's forwardedToEa omits it), same
 * read-only stance as GET_REGIME_SNAPSHOT. No fields: the requesting
 * envelope's `accountId` (or the lone connected terminal) already says whose
 * Market Watch is being asked for.
 */
export interface GetAvailableSymbolsPayload {}

/**
 * Multi-Symbol Price Streaming: "also stream live TICK/SYMBOL_INFO for
 * these symbols" -- forwarded to the EA as-is (relay.ts's forwardedToEa),
 * which replaces its extra watch-list wholesale with `symbols` (each export/
 * request here is a full snapshot, same contract as MARKET_WATCH_SYMBOLS).
 * `symbols` are expected to already be broker-native spellings -- the app's
 * symbol picker only ever hands back what the terminal itself calls an
 * instrument (see android_app's SymbolSelectorWidget doc comment) -- so
 * unlike EXECUTE_ORDER/DEPLOY_STRATEGY_X this type is deliberately not in
 * utils/symbolMapper.ts's SYMBOL_BEARING_TYPES: there is no canonical id here
 * to resolve. Never broadcast -- each terminal's own Market Watch spelling
 * for the "same" instrument can differ, so one app-side request can't
 * generalize across every connected account the way EXECUTE_ORDER's
 * per-terminal resolution does.
 */
export interface SubscribeSymbolsPayload {
  symbols: string[];
}

/**
 * Bridge->app reply to GET_AVAILABLE_SYMBOLS (Dynamic Symbol
 * Synchronization). Sent point-to-point to the requesting socket only, like
 * REGIME_SNAPSHOT -- each client may be looking at a different account, and
 * one account's Market Watch is meaningless to the others.
 */
export interface AvailableSymbolsPayload {
  /** Which terminal's Market Watch this describes; null when no single account could be resolved. */
  accountId: string | null;
  /**
   * One entry per Market Watch symbol: `broker` is the exact spelling to
   * trade with, `canonical` its broker-independent id (both `XAUUSDm` and
   * `GOLD` canonicalize to `XAUUSD`) for grouping and for matching a symbol
   * the trader picked while a different broker was connected.
   */
  symbols: { broker: string; canonical: string }[];
  /** False when no EA has exported a Market Watch for this account yet -- the app shows its "waiting for MT5" empty state rather than an empty picker. */
  synced: boolean;
  /** Mirrors MarketWatchSymbolsPayload.truncated for the cached export this was built from. */
  truncated: boolean;
  timestamp: number;
}

/** One open position, redacted to what the assistant needs to reason over -- no ticket id, no magic number. */
export interface AssistantContextPosition {
  symbol: string;
  direction: "BUY" | "SELL";
  volume: number;
  openPrice: number;
  floatingPnl: number;
}

/** Per-symbol net exposure, mirroring the app's DashboardState.exposureBySymbol. */
export interface AssistantContextExposure {
  symbol: string;
  netVolume: number;
}

export interface AssistantContextRegime {
  symbol: string;
  regime: "TRENDING" | "RANGING" | "UNKNOWN";
}

/**
 * The redacted account snapshot the app builds from its own DashboardState
 * (android_app's core/models/assistant_context.dart) and sends alongside
 * every question. Allow-listed by design: never a credential (HMAC/JWT
 * secrets aren't part of DashboardState in the first place, and the app's
 * context builder is unit-tested to pin that this stays true), and the raw
 * MT5 account id is deliberately omitted -- brokerCompanyRaw is useful
 * context without being as identifying.
 */
export interface AssistantContextPayload {
  balance: number | null;
  equity: number | null;
  currency: string | null;
  marginMode: string | null;
  brokerCompanyRaw: string | null;
  floatingPnl: number | null;
  drawdownUsedPercent: number | null;
  drawdownCeilingPercent: number | null;
  positions: AssistantContextPosition[];
  exposure: AssistantContextExposure[];
  regimes: AssistantContextRegime[];
  rulesArmed: {
    rescueActive: boolean;
    basketTargetArmed: boolean;
    profitCycleActive: boolean;
  };
}

/**
 * App->bridge, answered directly by the bridge -- never forwarded to the EA
 * (relay.ts's forwardedToEa deliberately omits it), same stance as
 * GetStructureSnapshotPayload. `question` is the trader's free-text (or a
 * quick-start pill's prefilled) question; `context` is built app-side from
 * data that already arrived over this same connection.
 */
export interface QAssistantPayload {
  question: string;
  context: AssistantContextPayload;
  /**
   * The most recent completed turns of this conversation, oldest first, so a
   * follow-up ("why?", "and EURUSD?") has something to refer to. The bridge
   * keeps no conversation state of its own (see qAssistant.schema.ts), so the
   * app replays what it already displays. Absent = a fresh conversation.
   */
  history?: AssistantHistoryTurn[];
  /**
   * True when the app has the "assistant may propose settings changes" flag
   * on. Only then does the bridge offer the model `propose_settings_change`
   * and may the reply carry `proposals`. Absent/false = exactly the old
   * read-only behaviour.
   */
  allowProposals?: boolean;
}

/**
 * The only wire commands the assistant may *propose*. A proposal is data
 * returned to the asking app; only the app sends the command, after the
 * trader confirms. Never includes orders, closes, cancels,
 * RESET_SAFETY_LOCKOUT or per-ticket/grid commands.
 */
export const ASSISTANT_PROPOSAL_COMMANDS = [
  "SET_EA_CONFIG",
  "SET_GLOBAL_BREAKEVEN",
  "SET_GLOBAL_BREAKEVEN_TRAIL",
  "ENABLE_AUTO_STRATEGY",
  "DISABLE_AUTO_STRATEGY",
  "SET_BASKET_TARGET",
  "SET_BASKET_EQUITY_TRAIL",
  "SET_TIME_EXIT_RULE",
  "SET_SYMBOL_BREAKEVEN_CLOSE",
  "SET_SYMBOL_BREAKEVEN_LOCK",
] as const;
export type AssistantProposalCommand = (typeof ASSISTANT_PROPOSAL_COMMANDS)[number];

/** A settings change the assistant suggests. Nothing has been applied; the app renders it as a confirm card. */
export interface AssistantProposalPayload {
  id: string;
  command: AssistantProposalCommand;
  /** Validated against the real command's schema; never contains `requestId`. */
  payload: Record<string, unknown>;
}

/** One completed question/answer exchange, replayed by the app as conversation memory. */
export interface AssistantHistoryTurn {
  question: string;
  answer: string;
}

/**
 * Bridge->app reply to Q_ASSISTANT. Sent point-to-point to the requesting
 * socket only, never broadcast. Buffered (v1): one complete answer, not
 * streamed chunks -- see docs/USABILITY_ROADMAP.md's AI Assistant phase for
 * why, and the stated upgrade path if that changes later.
 */
export interface AssistantResponsePayload {
  answer: string;
  /**
   * Names of the read-only data lookups the assistant made to produce this
   * answer (assistant/tools.ts), in call order without duplicates -- shown
   * under the answer so the trader can see what it was based on. Absent when
   * it answered from the snapshot alone.
   */
  toolsUsed?: string[];
  /** Suggested settings changes (only when the question had allowProposals). Data only -- see AssistantProposalPayload. */
  proposals?: AssistantProposalPayload[];
}

/**
 * News feed request (docs/NEWS_FEED_PLAN.md). App->bridge only, answered by
 * the bridge itself out of its global news cache -- never forwarded to the
 * EA (relay.ts's forwardedToEa omits it). No fields: news is identical for
 * every account, so there is nothing to parametrize, same reasoning as
 * GetAvailableSymbolsPayload immediately above.
 */
export interface GetNewsPayload {}

/** Closed, bridge-normalised impact rating -- the app never has to interpret a vendor's own rating scheme. */
export type NewsImpact = "high" | "medium" | "low";

/**
 * One scheduled economic-calendar entry, normalised by the bridge's news
 * provider adapter (src/news/) from whatever shape the configured vendor
 * actually returns. `actual`/`forecast`/`previous` are absent until the
 * event has fired -- the app renders a countdown instead of blanks.
 */
export interface CalendarEventPayload {
  at: number;
  currency: string;
  title: string;
  impact: NewsImpact;
  actual?: string;
  forecast?: string;
  previous?: string;
}

/**
 * One unscheduled headline. `url` opens externally (docs/NEWS_FEED_PLAN.md:
 * "Headlines link out; they are not reproduced in full") -- there is no
 * full article body on this payload by design, only enough to identify and
 * open the story.
 */
export interface HeadlinePayload {
  at: number;
  source: string;
  title: string;
  url: string;
}

/**
 * Bridge->app reply to GET_NEWS. Sent point-to-point to the requesting
 * socket only, from the one process-wide cache (news/newsCache.ts) --
 * unlike every account-scoped reply above, this is the same payload for
 * every client, so it is never broadcast either (broadcast() requires an
 * accountId, and news has none -- see wsServer.ts's sendNewsFeed).
 *
 * `available: false` covers both "no provider configured" and "the last
 * fetch attempt failed with nothing usable cached yet" -- the app shows one
 * "News is not configured on this bridge" empty state for both rather than
 * distinguishing a config problem from a transient one the trader can't act
 * on either way. `stale: true` with `available: true` is the normal
 * degraded case: a vendor outage after a successful fetch, still showing
 * the last good read, flagged honestly rather than looking live.
 */
export interface NewsFeedPayload {
  fetchedAt: number;
  stale: boolean;
  available: boolean;
  events: CalendarEventPayload[];
  headlines: HeadlinePayload[];
}

/**
 * Trade journal request (persistence/tradeJournal.ts). App->bridge only,
 * answered by the bridge itself out of its own append-only journal file for
 * this account -- never forwarded to the EA (relay.ts's forwardedToEa omits
 * it), same "bridge-native read" shape as GetAvailableSymbolsPayload/
 * GetNewsPayload above. Unlike those two, this one IS account-scoped (each
 * account's history lives in its own file), so all three fields are
 * optional filters rather than genuinely empty.
 */
export interface GetTradeHistoryPayload {
  symbol?: string;
  since?: number;
  limit?: number;
}

/** One journaled fill/close -- a direct superset of TradeUpdatePayload plus the `symbol` the bridge resolved for it (see wsServer.ts's resolveSymbolForTicket) and the `accountId` it belongs to. */
export interface TradeHistoryEntryPayload {
  accountId: string;
  ticket: number;
  orderId: string;
  /** "UNKNOWN" when the ticket wasn't found in the last cached BASKET_STATUS positions snapshot -- flagged, never silently dropped or guessed. */
  symbol: string;
  status: "FILLED" | "CLOSED";
  price?: number;
  volume?: number;
  profit?: number;
  commission?: number;
  swap?: number;
  /** profit + commission + swap on a CLOSED entry, same accounting DailyRealizedLossTracker uses; absent on FILLED. */
  netRealizedPnl?: number;
  timestamp: number;
  tranche?: string;
}

/**
 * Bridge->app reply to GET_TRADE_HISTORY. Sent point-to-point to the
 * requesting socket only, same as AvailableSymbolsPayload/NewsFeedPayload --
 * each client may be asking about a different account's history. Entries
 * are newest-first (persistence/tradeJournal.ts's TradeJournal.read).
 */
export interface TradeHistoryPayload {
  accountId: string;
  entries: TradeHistoryEntryPayload[];
}

/**
 * Equity history request (persistence/equityJournal.ts). App->bridge only,
 * answered by the bridge itself from the balance/equity samples it recorded
 * off the EA's ACCOUNT_INFO stream -- never forwarded to the EA (relay.ts's
 * forwardedToEa omits it). Account-scoped like GetTradeHistoryPayload: each
 * account's samples live in its own files. See getEquityHistory.schema.ts
 * for what each optional field means and why it is bounded.
 */
export interface GetEquityHistoryPayload {
  since?: number;
  maxPoints?: number;
  dayOffsetMinutes?: number;
}

/**
 * One chart point: the account as it stood at the end of a sampling bucket,
 * or of several neighbouring buckets merged to fit `maxPoints`. `high` and
 * `low` are the equity extremes seen inside it, kept through merging so a
 * spike between two points is not smoothed away.
 */
export interface EquityHistoryPointPayload {
  timestamp: number;
  balance: number;
  equity: number;
  high: number;
  low: number;
}

/**
 * One day of an account, in the request's own day boundary. `open` is the
 * previous day's `close` when the bridge recorded one, so an overnight gap
 * is counted in the day it showed up; on the first recorded day it is that
 * day's first sample. Equity figures include floating P&L; the two balance
 * figures move only when something is realized (or deposited/withdrawn).
 */
export interface EquityHistoryDayPayload {
  /** `YYYY-MM-DD` in the request's day boundary. */
  day: string;
  open: number;
  close: number;
  high: number;
  low: number;
  balanceOpen: number;
  balanceClose: number;
}

/** A fall from an equity peak, in account currency and as a percent of that peak. */
export interface EquityDrawdownPayload {
  amount: number;
  percent: number;
  /** When the peak / the low were recorded (sample time); null when there was no fall. */
  peakAt: number | null;
  troughAt: number | null;
}

/**
 * Figures over the requested range, computed on every recorded sample
 * before any merging -- so asking for fewer chart points can never hide a
 * drawdown. Drawdown is measured on equity (floating P&L included), from
 * the highest equity seen so far in the range.
 */
export interface EquityHistorySummaryPayload {
  startEquity: number;
  endEquity: number;
  startBalance: number;
  endBalance: number;
  peakEquity: number;
  maxDrawdown: EquityDrawdownPayload;
  /** How far the latest equity sits below the range's peak. `peakAt`/`troughAt` are always null here. */
  currentDrawdown: EquityDrawdownPayload;
}

/**
 * Bridge->app reply to GET_EQUITY_HISTORY. Sent point-to-point to the
 * requesting socket only, same as TradeHistoryPayload -- each client may be
 * asking about a different account. Bridge->app only: not part of
 * MessageType/payloadValidators, nothing sends it upstream. Never cached or
 * replayed: it answers one question at one moment.
 *
 * What this history is, so no screen overstates it:
 *   - It starts when the bridge first ran a build that records it
 *     (`recordingSince`), not when the account was opened.
 *   - It has gaps wherever the bridge or the terminal was not running.
 *   - `flowsKnown` is false: the EA does not report deposits and
 *     withdrawals, so one shows up as a step in balance and equity that a
 *     consumer cannot tell from a gain or a loss. A consumer must say so
 *     rather than present a deposit as profit. (Reserved for an EA build
 *     that reports them.)
 */
export interface EquityHistoryPayload {
  accountId: string;
  /** Account currency from the last ACCOUNT_INFO; absent until one arrived. */
  currency?: string;
  /** False when recording is switched off (EQUITY_HISTORY_ENABLED=false) -- "nothing yet" and "never will be" need different words on screen. */
  recording: boolean;
  /** Width of one recorded sample, in seconds (config.equityHistory.intervalSec). */
  intervalSec: number;
  dayOffsetMinutes: number;
  /** Time of the oldest sample the bridge holds for this account; null when it holds none. */
  recordingSince: number | null;
  flowsKnown: boolean;
  /** Oldest first, at most the request's `maxPoints`. */
  points: EquityHistoryPointPayload[];
  /** Oldest first. */
  days: EquityHistoryDayPayload[];
  /** Null when the range holds no sample. */
  summary: EquityHistorySummaryPayload | null;
}

/** One trading-hours window -- see setTradingPlan.schema.ts. */
export interface TradingPlanWindow {
  /** 0 (Sunday) to 6 (Saturday), in the plan's own day boundary. */
  days: number[];
  /** Minute of the plan day, inclusive. */
  start: number;
  /** Minute of the plan day, exclusive. */
  end: number;
}

/**
 * The trader's rules for one account. Every rule is optional: absent means
 * switched off. See setTradingPlan.schema.ts for each rule's meaning and
 * bounds. A rule can only refuse a new entry -- never open, close or modify
 * a position.
 */
export interface TradingPlanRules {
  dailyLossLimitPercent?: number;
  weeklyLossLimitPercent?: number;
  maxEntriesPerDay?: number;
  cooldown?: { afterLosses: number; minutes: number };
  tradingHours?: { windows: TradingPlanWindow[] };
  maxRiskPerOrderPercent?: number;
  dayProfitLock?: { targetPercent: number; giveBackPercent?: number };
}

/**
 * SET_TRADING_PLAN: the whole plan the trader wants for one account
 * (the envelope's accountId). App->bridge only, answered by the bridge with
 * TRADING_PLAN_STATE -- never forwarded to the EA. Accepted only from an
 * unrestricted device, the same audience rule as SYNC_ALERT_RULES.
 */
export interface SetTradingPlanPayload {
  rules: TradingPlanRules;
  dayOffsetMinutes: number;
  commitment: boolean;
}

/** Why the plan refused, or would refuse, a new entry. Each is an ERROR `code` on the wire. */
export const TRADING_PLAN_REFUSAL_CODES = [
  "PLAN_DAILY_LOSS",
  "PLAN_WEEKLY_LOSS",
  "PLAN_DAY_LOCKED_IN",
  "PLAN_OUTSIDE_HOURS",
  "PLAN_COOLDOWN",
  "PLAN_MAX_ENTRIES",
  "PLAN_RISK_PER_ORDER",
] as const;

export type TradingPlanRefusalCode = (typeof TRADING_PLAN_REFUSAL_CODES)[number];

/** A plan as it applies, with when it was last changed. */
export interface TradingPlanSettingsPayload extends SetTradingPlanPayload {
  updatedAt: number;
}

/**
 * Bridge->app only: not part of MessageType/payloadValidators, nothing
 * sends it upstream. The plan for one account and where the account stands
 * against it.
 *
 * Current state, so it IS cached and replayed to a newly connecting client
 * (a trader must see "locked until 00:00" the moment the app opens, not
 * after the next change). It is pushed when the plan changes, when a lock
 * starts or ends, when the day rolls over and when the day's counters move.
 * It is NOT pushed on every equity reading: the app works out the room left
 * itself from `day.startBalance`, the rules and its own live equity.
 */
export interface TradingPlanStatePayload {
  accountId: string;
  /** The plan in force. Null when the account has none. */
  plan: TradingPlanSettingsPayload | null;
  /** A loosening change waiting for the next day boundary (commitment). Null when none is waiting. */
  pending: (SetTradingPlanPayload & { effectiveAt: number }) | null;
  day: {
    startedAt: number;
    endsAt: number;
    /**
     * Balance at the first reading of this plan day. Null until the EA has
     * reported once -- the loss and profit rules cannot be judged before
     * that and let entries through (the same fail-open stance the risk
     * guards take on missing data).
     */
    startBalance: number | null;
    /** Entries sent through the bridge today. */
    entries: number;
    /** Entries the plan refused today. A refusal is the plan working, not a breach. */
    refusals: number;
    /** Trades opened by hand in MT5 today while the plan was refusing entries -- the one thing the bridge cannot stop. */
    breaks: number;
    /** Best gain of the day so far, percent of `startBalance`. Backs the give-back rule. */
    peakGainPercent: number;
  };
  week: {
    startedAt: number;
    endsAt: number;
    startBalance: number | null;
  };
  /**
   * Why a new entry would be refused right now. Null when one would be
   * judged on its own merits. `until` is when this reason ends on its own;
   * null when the bridge cannot tell.
   */
  lock: { code: TradingPlanRefusalCode; reason: string; until: number | null } | null;
  /** Losing orders in a row, as the pause-after-losses rule counts them. */
  consecutiveLosses: number;
  asOf: number;
}

/**
 * Terminal provisioning (terminals/terminalProvisioner.ts): add an MT5
 * account from the app. App->bridge only, answered by the bridge -- never
 * forwarded to the EA (relay.ts's forwardedToEa omits it), since no EA
 * exists for the account until the bridge has launched its terminal.
 * Accepted only from an unrestricted device token (no `accounts` claim):
 * starting a terminal is a bridge-admin act, not something one scoped
 * trader's device should be able to do to a shared VPS.
 *
 * `password` must never be logged, cached or echoed -- see
 * addAccount.schema.ts.
 */
export interface AddAccountPayload {
  login: string;
  /**
   * The broker server's name as MT5 spells it, or its address as host:port
   * (since bridge 1.45.0), which needs no entry in the terminal's server list.
   */
  server: string;
  password: string;
  preset: "Standard_Account" | "FTMO_Challenge";
  chartSymbol?: string;
  chartPeriod?: "M1" | "M5" | "M15" | "M30" | "H1" | "H4" | "D1" | "W1" | "MN1";
}

/** Relaunch one bridge-managed terminal. Same routing and admin-only stance as AddAccountPayload. */
export interface RestartTerminalPayload {
  login: string;
  /** Optional re-supplied credential; omitted means "resume the login the terminal saved". */
  password?: string;
}

/** Power a bridge-managed terminal off and keep it off (standby). Same routing and admin-only stance as AddAccountPayload. */
export interface StopTerminalPayload {
  login: string;
}

/** Power a standby terminal back on. `password` as in RestartTerminalPayload. */
export interface StartTerminalPayload {
  login: string;
  password?: string;
}

/** Kill the terminal and drop it from the registry (its folder stays on disk). */
export interface DeleteTerminalPayload {
  login: string;
}

/** No fields: the managed-terminal list is bridge-wide, same reasoning as GetNewsPayload. */
export interface ListManagedTerminalsPayload {}

/**
 * Lifecycle of one bridge-managed terminal:
 *   - "starting": launched, waiting for its EA's INIT handshake.
 *   - "running": the EA for this login has connected.
 *   - "not_connected": the process was started (or found already running)
 *     but no EA is connected for it right now -- it timed out after a
 *     restart, or its EA dropped the link.
 *   - "stopped": the terminal process exited.
 *   - "failed": an ADD_ACCOUNT did not end with a connected EA. The bridge
 *     has stopped the process and dropped the account from its registry, so
 *     the trader can add it again; `lastError` says why.
 */
export type ManagedTerminalState = "starting" | "running" | "not_connected" | "stopped" | "failed";

/**
 * Which step a "starting" terminal is on, in order:
 *   - "cloning": copying the template install into the account's folder
 *     (the only slow step, so it alone carries `progress`).
 *   - "configuring": installing the EA + preset and writing the startup ini.
 *   - "launching": starting terminal64.exe.
 *   - "logging_in": the process is up; waiting for its EA to connect (INIT).
 */
export type ManagedTerminalStage = "cloning" | "configuring" | "launching" | "logging_in";

/**
 * One bridge-managed terminal. Never carries the password. Bridge-built,
 * bridge->app only (not part of MessageType/payloadValidators): the whole
 * payload of a TERMINAL_STATUS push, and one entry of MANAGED_TERMINALS.
 */
export interface ManagedTerminalPayload {
  login: string;
  server: string;
  preset: string;
  state: ManagedTerminalState;
  addedAt: number;
  /** Operator-readable reason for "failed"/"not_connected"/"stopped"; absent while healthy. */
  lastError?: string;
  /** Only while `state` is "starting"; absent otherwise. Apps must tolerate values they don't know. */
  stage?: ManagedTerminalStage;
  /** 0-100 within "cloning"; absent for the other stages. */
  progress?: number;
  /** True while powered off on purpose (STOP_TERMINAL); `state` is then "stopped" with no `lastError`. Absent on older bridges. */
  standby?: boolean;
  /** True on the final push after DELETE_TERMINAL: apps drop the entry. */
  removed?: boolean;
}

/**
 * Bridge->app reply to LIST_MANAGED_TERMINALS, point-to-point to the asking
 * socket. Not part of MessageType/payloadValidators.
 *
 * `available: false` means this bridge cannot provision at all (not Windows,
 * or TERMINAL_TEMPLATE_DIR unset/missing) -- the app hides "Add account"
 * rather than offer a control that can only fail. `reason` says which.
 */
export interface ManagedTerminalsPayload {
  available: boolean;
  reason?: string;
  maxTerminals: number;
  terminals: ManagedTerminalPayload[];
}

export type AlertRuleKind = "priceCross" | "percentMove" | "trendFlip" | "pnlThreshold";
export type AlertRuleDirection = "up" | "down";

/**
 * One alert rule definition as the app sends it (syncAlertRules.schema.ts).
 * Mirrors android_app's AlertRule minus its evaluation state, which the
 * bridge owns -- see that schema's doc comment.
 */
export interface AlertRuleDefinition {
  id: string;
  symbol: string;
  kind: AlertRuleKind;
  direction: AlertRuleDirection;
  threshold: number;
  /** Required in practice for percentMove only; a rule without one never fires (alerts/alertEvaluator.ts). */
  anchorPrice?: number;
  enabled: boolean;
  oneShot: boolean;
  cooldownSeconds: number;
  /** Epoch ms of the last fire the app has seen -- its acknowledgement, see syncAlertRules.schema.ts. */
  lastFiredAt?: number;
}

/** App->bridge full snapshot of the trader's alert rules. Bridge-answered, never forwarded to the EA. */
export interface SyncAlertRulesPayload {
  rules: AlertRuleDefinition[];
}

/**
 * Bridge->app only (wsServer.ts's broadcastAlertFired) -- not part of
 * MessageType/payloadValidators, since nothing sends it upstream. A
 * point-in-time event: deliberately NOT cached or replayed to newly
 * connecting clients, or an app opened an hour later would pop a stale
 * alert as news. What a closed app missed reaches it through
 * ALERT_RULES_STATE instead, silently.
 */
export interface AlertFiredPayload {
  ruleId: string;
  symbol: string;
  /** Human-readable, same text the Telegram/Discord message carries. */
  message: string;
  /** Epoch ms. */
  firedAt: number;
  /** True when a one-shot rule disarmed itself by firing. */
  disabled: boolean;
}

/**
 * Bridge->app reply to SYNC_ALERT_RULES, point-to-point to the syncing
 * socket: the bridge's view of each rule after the merge. Lets an app that
 * was closed while rules fired catch up (last fire time, a one-shot now
 * disabled) without replaying each fire as a notification.
 */
export interface AlertRulesStatePayload {
  rules: { id: string; enabled: boolean; lastFiredAt?: number }[];
}
