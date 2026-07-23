/**
 * Manual force-close command (Android -> EA). Not tranche-restricted at the
 * wire level -- the EA closes whatever ticket it's asked to, as long as the
 * position's magic number belongs to this EA -- but the reference Android UI
 * only ever surfaces the action for Runner (tranche C) positions, via the
 * "Close Runner" button.
 */
export const closePositionSchema = {
  $id: "CLOSE_POSITION",
  type: "object",
  additionalProperties: false,
  required: ["ticket"],
  properties: {
    ticket: { type: "integer", exclusiveMinimum: 0 },
    reason: { type: "string", maxLength: 64 },
  },
} as const;
