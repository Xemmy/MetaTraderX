/**
 * App-level idle heartbeat (Real-Time Telemetry Fix): the app sends this
 * every couple seconds regardless of whether the trader is actively
 * submitting orders, purely so [WsRelayServer] has something to ACK and the
 * client's existing ACK-timestamp latency tracking (websocket_service.dart's
 * _trackLatency) keeps producing a fresh reading instead of going stale the
 * moment order flow goes quiet. No fields, and -- like GET_REGIME_SNAPSHOT/
 * GET_AVAILABLE_SYMBOLS -- answered directly by wsServer.ts and never
 * forwarded to the EA (see relay.ts's forwardedToEa).
 */
export const pingSchema = {
  $id: "PING",
  type: "object",
  additionalProperties: false,
  properties: {},
} as const;
