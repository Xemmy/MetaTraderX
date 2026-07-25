/**
 * Arms/disarms Runner Isolation for ONE Strategy X grid (see
 * SetRunnerIsolationPayload in ./types.ts). orderId -- the grid's deployId
 * -- is required even for disarm, because the rule is per grid; whether
 * that deployId actually names a live grid is validated by the EA, which
 * owns the deploy registry.
 */
export const setRunnerIsolationSchema = {
  $id: "SET_RUNNER_ISOLATION",
  type: "object",
  additionalProperties: false,
  required: ["enabled", "orderId"],
  properties: {
    enabled: { type: "boolean" },
    orderId: { type: "string", minLength: 1, maxLength: 64 },
  },
} as const;
