/// Granular TP/SL modification (matches vps_bridge's MODIFY_SL_TP schema).
/// Exactly one of [ticket]/[orderId] may be set for a narrow scope --
/// [ticket] targets one position, [orderId] targets every leg of one grid
/// deploy or tranche group -- using absolute prices via [sl]/[tp]. Leaving
/// both unset targets every position on the resolved account instead, using
/// [slPips]/[tpPips] (a distance from each position's OWN entry price)
/// since an absolute price can't generalize across positions on different
/// symbols/directions.
class ModifySlTpPayload {
  const ModifySlTpPayload({
    this.ticket,
    this.orderId,
    this.sl,
    this.tp,
    this.slPips,
    this.tpPips,
  }) : assert(ticket == null || orderId == null, 'ticket and orderId are mutually exclusive');

  final int? ticket;
  final String? orderId;
  final double? sl;
  final double? tp;
  final double? slPips;
  final double? tpPips;

  Map<String, Object?> toJson() => {
        if (ticket != null) 'ticket': ticket,
        if (orderId != null) 'orderId': orderId,
        if (sl != null) 'sl': sl,
        if (tp != null) 'tp': tp,
        if (slPips != null) 'slPips': slPips,
        if (tpPips != null) 'tpPips': tpPips,
      };
}
