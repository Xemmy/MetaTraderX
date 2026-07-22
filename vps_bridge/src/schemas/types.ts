export type MessageType = "ACCOUNT_INFO" | "EXECUTE_ORDER" | "TRADE_UPDATE";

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
}
