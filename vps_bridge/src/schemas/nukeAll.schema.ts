/**
 * CANCEL_PENDINGS + CLOSE_ALL in one call -- the whole-basket kill switch.
 * Still magic-number scoped like every other command: this never touches a
 * position or pending order the EA doesn't own, even under NUKE_ALL. No
 * fields.
 */
export const nukeAllSchema = {
  $id: "NUKE_ALL",
  type: "object",
  additionalProperties: false,
  properties: {},
} as const;
