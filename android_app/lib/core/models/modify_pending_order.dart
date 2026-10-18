/// Edits ONE resting pending order (matches vps_bridge's
/// MODIFY_PENDING_ORDER schema). Every field is optional and a null one is
/// left unchanged by the EA; at least one must be set.
///
/// `sl`/`tp` 0 REMOVES that stop and `expiresInMinutes` 0 makes the order
/// good-till-cancelled -- MT5's own "unset" conventions, so callers pass 0
/// deliberately rather than null when the trader cleared a field.
///
/// Expiry is relative (minutes from now) because MT5 expirations are in the
/// broker's server time, which the phone doesn't know; the EA adds it to
/// its own TimeTradeServer().
class ModifyPendingOrderPayload {
  const ModifyPendingOrderPayload({required this.ticket, this.price, this.sl, this.tp, this.expiresInMinutes})
      : assert(price != null || sl != null || tp != null || expiresInMinutes != null, 'nothing to change');

  final int ticket;
  final double? price;
  final double? sl;
  final double? tp;

  /// Minutes from now; 0 = GTC.
  final int? expiresInMinutes;

  bool get hasChanges => price != null || sl != null || tp != null || expiresInMinutes != null;

  Map<String, Object?> toJson() => {
        'ticket': ticket,
        if (price != null) 'price': price,
        if (sl != null) 'sl': sl,
        if (tp != null) 'tp': tp,
        if (expiresInMinutes != null) 'expiresInMinutes': expiresInMinutes,
      };
}
