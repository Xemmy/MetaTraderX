export type MessageType =
  | "ACCOUNT_INFO"
  | "EXECUTE_ORDER"
  | "TRADE_UPDATE"
  | "CLOSE_POSITION"
  | "SET_GLOBAL_BREAKEVEN"
  | "DEPLOY_STRATEGY_X"
  | "CANCEL_PENDINGS"
  | "CLOSE_ALL"
  | "NUKE_ALL"
  | "SET_BASKET_TARGET"
  | "SET_BASKET_EQUITY_TRAIL"
  | "SCALE_OUT"
  | "SET_TIME_EXIT_RULE"
  | "MODIFY_SL_TP";

export interface AccountInfoPayload {
  broker: string;
  accountId: string;
  balance: number;
  equity: number;
  currency: string;
  leverage: number;
  server: string;
}

export interface ExecuteOrderPayload {
  orderId: string;
  symbol: string;
  side: "BUY" | "SELL";
  volume: number;
  stopLoss: number;
  takeProfit?: number;
  comment?: string;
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
}

export interface ClosePositionPayload {
  ticket: number;
  reason?: string;
}

export interface SetGlobalBreakevenPayload {
  enabled: boolean;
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

export interface ScaleOutPayload {
  percent: number;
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
}
