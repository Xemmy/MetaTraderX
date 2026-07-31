/**
 * Dynamic Symbol Synchronization: "which symbols does the connected MT5
 * terminal actually have in its Market Watch?". No fields -- the signed
 * envelope's own `accountId` (or the single connected terminal) identifies
 * whose list is being asked for, same as CANCEL_PENDINGS/CLOSE_ALL carry no
 * fields of their own.
 *
 * Answered by the bridge from its cached MARKET_WATCH_SYMBOLS export
 * (utils/symbolMapper.ts) and never forwarded to the EA, so the app can fire
 * it on every symbol-picker open without costing the MT5 terminal anything.
 * Read-only: it places nothing and modifies nothing.
 */
export const getAvailableSymbolsSchema = {
  $id: "GET_AVAILABLE_SYMBOLS",
  type: "object",
  additionalProperties: false,
  properties: {},
} as const;
