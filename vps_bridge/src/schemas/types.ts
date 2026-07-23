export type MessageType =
  | "ACCOUNT_INFO"
  | "EXECUTE_ORDER"
  | "TRADE_UPDATE"
  | "CLOSE_POSITION"
  | "SET_GLOBAL_BREAKEVEN"
  | "DEPLOY_STRATEGY_X";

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
}
