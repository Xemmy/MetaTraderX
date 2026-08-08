/**
 * STOP_PROFIT_CYCLE: wind down the cycle running on one position.
 *
 * Closes the cycle's open SCALP legs and nothing else. The target
 * position is left exactly as it is, at whatever size the shaves have
 * brought it down to -- stopping an amortization is not a request to
 * realize what remains of the loss, and there is deliberately no field
 * that could ask for that. CLOSE_POSITION and REDUCE_POSITION already
 * exist for a trader who does want it, and they say so on the button.
 */
export const stopProfitCycleSchema = {
  $id: "STOP_PROFIT_CYCLE",
  type: "object",
  additionalProperties: false,
  required: ["targetTicket"],
  properties: {
    /** Decimal string, for the 64-bit reason given in startProfitCycle.schema.ts. */
    targetTicket: { type: "string", pattern: "^[0-9]+$", minLength: 1, maxLength: 20 },
  },
} as const;
