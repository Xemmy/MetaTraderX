/** Outer envelope wrapping every signed WSS message. */
export const envelopeSchema = {
  $id: "ENVELOPE",
  type: "object",
  additionalProperties: false,
  required: ["type", "timestamp", "nonce", "signature", "payload"],
  properties: {
    type: {
      type: "string",
      enum: [
        "ACCOUNT_INFO",
        "EXECUTE_ORDER",
        "TRADE_UPDATE",
        "CLOSE_POSITION",
        "SET_GLOBAL_BREAKEVEN",
        "DEPLOY_STRATEGY_X",
        "DEPLOY_STRATEGY_Z_VWAP",
        "DEPLOY_STRATEGY_ENVELOPES",
        "CANCEL_PENDINGS",
        "CLOSE_ALL",
        "NUKE_ALL",
        "REVERSE_ALL",
        "PANIC_BREAKEVEN",
        "SET_BASKET_TARGET",
        "SET_BASKET_EQUITY_TRAIL",
        "SET_SYMBOL_BREAKEVEN_CLOSE",
        "SCALE_OUT",
        "REDUCE_POSITION",
        "RESCUE_HEDGE",
        "SET_EA_CONFIG",
        "START_PROFIT_CYCLE",
        "STOP_PROFIT_CYCLE",
        "SET_TIME_EXIT_RULE",
        "MODIFY_SL_TP",
        "MODIFY_GRID",
        "SET_RUNNER_ISOLATION",
        "SET_GRID_RUN_MODE",
        "GET_REGIME_SNAPSHOT",
        "GET_STRUCTURE_SNAPSHOT",
        "REQUEST_STRUCTURE_ANALYSIS",
        "GET_AVAILABLE_SYMBOLS",
        "SUBSCRIBE_SYMBOLS",
        "RESET_ZONE",
        "RESET_SAFETY_LOCKOUT",
        "ACTIVATE_DORMANT_GRID",
        "ENABLE_AUTO_STRATEGY",
        "DISABLE_AUTO_STRATEGY",
        "PING",
      ],
    },
    timestamp: { type: "integer" },
    nonce: { type: "string", minLength: 8, maxLength: 128 },
    signature: { type: "string", minLength: 32, maxLength: 128, pattern: "^[0-9a-fA-F]+$" },
    payload: { type: "object" },
    // Multi-account routing (CLAUDE.md "simultaneous multi-account
    // routing"): identifies which MT5 terminal a command targets. Omitted
    // when there's exactly one terminal connected (routed there by
    // default) or when `broadcast` is true.
    accountId: { type: "string", minLength: 1, maxLength: 64 },
    // Trade Copier mode: fan this command out to every connected terminal
    // instead of routing to a single accountId.
    broadcast: { type: "boolean" },
  },
} as const;
