/**
 * One-shot: closes every open position this EA owns and immediately
 * reopens the same volume on the opposite side, mirroring each position's
 * own SL distance onto the new entry. Magic-number scoped like every other
 * basket command -- never touches a position the EA doesn't own. No
 * fields.
 */
export const reverseAllSchema = {
  $id: "REVERSE_ALL",
  type: "object",
  additionalProperties: false,
  properties: {},
} as const;
