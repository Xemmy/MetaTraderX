/**
 * Unlatches the EA's equity kill-switch (BridgeEA.mq5's
 * HandleResetSafetyLockout), re-enabling trading after a MAX_DRAWDOWN halt.
 * No fields: the envelope's own accountId picks the terminal, and the EA
 * re-seeds its high-water mark from that terminal's current equity rather
 * than taking a value off the wire.
 *
 * The app does NOT clear its Safety Lockout banner on send -- it waits for
 * the EA's SAFETY_LOCKOUT_CLEARED confirmation, which is also what tells
 * this bridge to drop its cached EMERGENCY_HALT (see ws/wsServer.ts).
 */
export const resetSafetyLockoutSchema = {
  $id: "RESET_SAFETY_LOCKOUT",
  type: "object",
  additionalProperties: false,
  properties: {},
} as const;
