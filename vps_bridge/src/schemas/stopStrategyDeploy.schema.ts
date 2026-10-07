/**
 * Ends a standing Strategy N (Night Scalp) or Strategy S (Swing) deploy by
 * its deployId. Those deploys are persisted on the EA and survive restarts,
 * so without this command they would run forever. Strategy Z VWAP and Grid
 * deploys are not affected -- the EA rejects an unknown deployId.
 *
 * `closePositions` is optional and defaults to false: stopping a deploy
 * should never close a trade the trader didn't explicitly ask to close. The
 * deploy's open position otherwise keeps its broker-side SL/TP.
 */
export const stopStrategyDeploySchema = {
  $id: "STOP_STRATEGY_DEPLOY",
  type: "object",
  additionalProperties: false,
  required: ["deployId"],
  properties: {
    deployId: { type: "string", minLength: 1, maxLength: 64 },
    closePositions: { type: "boolean" },
  },
} as const;
