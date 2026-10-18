/**
 * Cancels ONE resting pending order by ticket (Android -> EA) -- the per-row
 * counterpart to CANCEL_PENDINGS' all-or-nothing sweep.
 *
 * The EA accepts any ticket inside the Basket Command Scope
 * (IsCommandableMagic), the same set BASKET_STATUS.pendingOrders lists, and
 * refuses Strategy X grid legs: a grid owns its levels (Zone Exhaustion
 * re-arm would re-place a leg cancelled from outside), so those go through
 * MODIFY_GRID / STOP_STRATEGY_DEPLOY instead.
 */
export const cancelPendingOrderSchema = {
  $id: "CANCEL_PENDING_ORDER",
  type: "object",
  additionalProperties: false,
  required: ["ticket"],
  properties: {
    ticket: { type: "integer", exclusiveMinimum: 0 },
  },
} as const;
