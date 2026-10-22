import 'execute_order.dart';

/// SL/TP modify modes -- see [ModifySlTpPayload.mode]. Determines whether
/// [ModifySlTpPayload.sl]/[ModifySlTpPayload.tp] are absolute prices or a
/// pips distance from each targeted position's own entry price, or (money)
/// whether [ModifySlTpPayload.slMoney]/[ModifySlTpPayload.tpMoney] give the
/// amount each position loses at its SL / makes at its TP.
enum SlTpMode {
  price('price'),
  pips('pips'),
  money('money');

  const SlTpMode(this.wireValue);
  final String wireValue;
}

/// What a money-mode amount ([ModifySlTpPayload.slMoney]/[tpMoney]) is
/// measured against -- see [ModifySlTpPayload.moneyBasis].
enum MoneyBasis {
  perPosition('perPosition'),
  combined('combined');

  const MoneyBasis(this.wireValue);
  final String wireValue;
}

/// Which side of the entry a money-mode stop ([ModifySlTpPayload.slMoney])
/// lands on -- see [ModifySlTpPayload.slMoneySide].
enum SlMoneySide {
  loss('loss'),
  profit('profit');

  const SlMoneySide(this.wireValue);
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
    this.direction,
    this.sl,
    this.tp,
    this.slPips,
    this.tpPips,
    this.slMoney,
    this.tpMoney,
    this.moneyBasis,
    this.slMoneySide,
  }) : assert(ticket == null || orderId == null, 'ticket and orderId are mutually exclusive'),
       assert(orderId == null || applyToAll != true, 'applyToAll is not supported with orderId scope'),
       assert(direction == null || applyToAll == true,
           'direction narrows an applyToAll batch; it means nothing on a single ticket'),
       assert(moneyBasis != MoneyBasis.combined || (applyToAll == true && direction != null && ticket != null),
           'a combined money amount needs one side of one symbol: ticket + applyToAll + direction'),
       assert(slMoneySide == null || slMoney != null, 'slMoneySide qualifies slMoney; it means nothing without it');

  final int? ticket;
  final String? orderId;
  final SlTpMode? mode;
  final bool? applyToAll;

  /// Narrows an [applyToAll] batch to one side of the symbol. Null = both.
  ///
  /// Matters on a hedging account, where a pair can hold buys and sells at
  /// the same time: one absolute stop price cannot be valid for both, since
  /// a level that protects a long is already breached for a short. Sending
  /// it without [applyToAll] is meaningless, hence the assert -- a single
  /// ticket already has exactly one side.
  final OrderSide? direction;

  final double? sl;
  final double? tp;
  final double? slPips;
  final double? tpPips;

  /// Money mode ([SlTpMode.money]): the amount, in account currency, that
  /// EACH targeted position loses if its SL is hit / makes at its TP, at that
  /// position's own lots. The EA converts it to a price distance from entry.
  final double? slMoney;
  final double? tpMoney;

  /// What [slMoney]/[tpMoney] are measured against. Null = per position
  /// (the EA's default, and all an older EA build understands).
  /// [MoneyBasis.combined] makes the amount the batch's TOTAL: the EA puts
  /// ONE shared price on the whole side, from the volume-weighted average
  /// entry, so every position together loses / makes the amount -- what the
  /// "Averages per pair" sheet means. Per position there, a $500 max loss on
  /// 32 legs would be 32 different stops and $16,000 of risk.
  final MoneyBasis? moneyBasis;

  /// Which side [slMoney] puts the stop on. Null = [SlMoneySide.loss] (what
  /// money mode always meant). [SlMoneySide.profit] makes [slMoney] the profit
  /// the stop locks in. An EA build that predates the field ignores it and
  /// would place a loss stop instead.
  final SlMoneySide? slMoneySide;

  Map<String, Object?> toJson() => {
        if (ticket != null) 'ticket': ticket,
        if (orderId != null) 'orderId': orderId,
        if (mode != null) 'mode': mode!.wireValue,
        if (applyToAll != null) 'applyToAll': applyToAll,
        if (direction != null) 'direction': direction == OrderSide.buy ? 'BUY' : 'SELL',
        if (sl != null) 'sl': sl,
        if (tp != null) 'tp': tp,
        if (slPips != null) 'slPips': slPips,
        if (tpPips != null) 'tpPips': tpPips,
        if (slMoney != null) 'slMoney': slMoney,
        if (tpMoney != null) 'tpMoney': tpMoney,
        if (moneyBasis != null) 'moneyBasis': moneyBasis!.wireValue,
        if (slMoneySide != null) 'slMoneySide': slMoneySide!.wireValue,
      };
}
