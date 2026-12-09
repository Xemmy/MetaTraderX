/**
 * Clears the bridge's rolling 24h realized-loss ledger for one account
 * (risk/gridRiskGuard.ts's DailyRealizedLossTracker), which is what trips
 * DAILY_LOSS_LIMIT_EXCEEDED (config.risk.maxDailyLossMoney). Unlike
 * RESET_SAFETY_LOCKOUT this never reaches the EA -- the ledger is a
 * bridge-side in-memory/journal-seeded structure, not an EA kill-switch --
 * so it is answered entirely by wsServer.ts and omitted from relay.ts's
 * forwardedToEa.
 *
 * Deliberately admin-only (mayManageTerminals), the same audience as
 * RESET_SAFETY_LOCKOUT/terminal management: this clears a capital-
 * protection guard's own memory of recent losses, not a judgement call a
 * scoped device should be able to wave through on its own.
 *
 * `accountId` is carried on the envelope, not in this payload -- the
 * command's own ledger key is whichever account the envelope resolves to.
 */
export const resetDailyLossLimitSchema = {
  $id: "RESET_DAILY_LOSS_LIMIT",
  type: "object",
  additionalProperties: false,
  properties: {},
} as const;
