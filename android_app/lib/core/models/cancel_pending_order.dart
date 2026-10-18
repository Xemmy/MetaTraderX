/// Cancels ONE resting pending order (matches vps_bridge's
/// CANCEL_PENDING_ORDER schema) -- the per-row counterpart to
/// CANCEL_PENDINGS. The EA refuses Strategy X grid legs; those are edited
/// through the grid's own sheet ([PendingOrder.isGridLeg]).
class CancelPendingOrderPayload {
  const CancelPendingOrderPayload({required this.ticket});

  final int ticket;

  Map<String, Object?> toJson() => {'ticket': ticket};
}
