/// SL/TP modify modes -- see [ModifySlTpPayload.mode]. Determines whether
/// [ModifySlTpPayload.sl]/[ModifySlTpPayload.tp] are absolute prices or a
/// pips distance from each targeted position's own entry price.
enum SlTpMode {
  price('price'),
  pips('pips');

  const SlTpMode(this.wireValue);
  final String wireValue;
}

/// Granular TP/SL modification (matches vps_bridge's MODIFY_SL_TP schema).
/// Exactly one of [ticket]/[orderId] may be set for a narrow scope --
/// [ticket] targets one position (or, with [applyToAll], every position on
/// that ticket's own symbol), [orderId] targets every leg of one grid
/// deploy or tranche group. Leaving both unset targets every position on
/// the resolved account instead.
///
/// [mode] picks how [sl]/[tp] are interpreted: [SlTpMode.price] (the
/// default when [mode] is omitted) treats them as absolute prices;
/// [SlTpMode.pips] treats them as a pips distance from each targeted
/// position's OWN entry price, applied on the correct side for its
/// direction -- the only mode that makes sense when [applyToAll] spans
/// positions on different symbols/directions. [slPips]/[tpPips] remain as
/// a legacy alias for [SlTpMode.pips] and take priority over [sl]/[tp] when
/// both are present.
class ModifySlTpPayload {
  const ModifySlTpPayload({
    this.ticket,
    this.orderId,
    this.mode,
    this.applyToAll,
    this.sl,
    this.tp,
    this.slPips,
    this.tpPips,
  }) : assert(ticket == null || orderId == null, 'ticket and orderId are mutually exclusive'),
       assert(orderId == null || applyToAll != true, 'applyToAll is not supported with orderId scope');

  final int? ticket;
  final String? orderId;
  final SlTpMode? mode;
  final bool? applyToAll;
  final double? sl;
  final double? tp;
  final double? slPips;
  final double? tpPips;

  Map<String, Object?> toJson() => {
        if (ticket != null) 'ticket': ticket,
        if (orderId != null) 'orderId': orderId,
        if (mode != null) 'mode': mode!.wireValue,
        if (applyToAll != null) 'applyToAll': applyToAll,
        if (sl != null) 'sl': sl,
        if (tp != null) 'tp': tp,
        if (slPips != null) 'slPips': slPips,
        if (tpPips != null) 'tpPips': tpPips,
      };
}
