/// Basket & Execution Control Tools payloads (matches vps_bridge's
/// cancelPendings/closeAll/nukeAll/setBasketTarget/setBasketEquityTrail/
/// scaleOut/setTimeExitRule schemas). CANCEL_PENDINGS, CLOSE_ALL and
/// NUKE_ALL take no fields -- an empty JSON object is sent for those, no
/// dedicated payload class needed.
/// Arms/disarms an auto-flatten rule: once the basket's total floating
/// profit reaches [targetMoney], the EA flattens the whole basket and
/// disarms itself (one-shot -- send again to arm it for the next basket).
class SetBasketTargetPayload {
  const SetBasketTargetPayload({required this.enabled, this.targetMoney});

  final bool enabled;
  final double? targetMoney;

  Map<String, Object?> toJson() => {
        'enabled': enabled,
        if (targetMoney != null) 'targetMoney': targetMoney,
      };
}

/// Tracks the basket's floating-profit high-water mark while armed; once
/// profit gives back [trailMoney] from that peak, the EA flattens the whole
/// basket and disarms itself (one-shot, same as [SetBasketTargetPayload]).
class SetBasketEquityTrailPayload {
  const SetBasketEquityTrailPayload({required this.enabled, this.trailMoney});

  final bool enabled;
  final double? trailMoney;

  Map<String, Object?> toJson() => {
        'enabled': enabled,
        if (trailMoney != null) 'trailMoney': trailMoney,
      };
}

/// One-shot: partially closes [percent] of every open position's volume
/// immediately.
class ScaleOutPayload {
  const ScaleOutPayload({required this.percent});

  final double percent;

  Map<String, Object?> toJson() => {'percent': percent};
}

/// One-shot: partially closes [percent] of ONE named position's volume.
///
/// The per-ticket counterpart to [ScaleOutPayload], which applies a single
/// percent to every position the EA owns and so cannot trim one trade.
///
/// The EA accepts this on a position it owns, or on a hand-opened one the
/// trader has explicitly adopted via a rescue. It is also the honest answer
/// to "reduce this position" on a netting account, where a hedge is
/// impossible and an opposite-side order is a partial close anyway.
class ReducePositionPayload {
  const ReducePositionPayload({required this.ticket, required this.percent});

  final int ticket;
  final double percent;

  Map<String, Object?> toJson() => {'ticket': ticket, 'percent': percent};
}

/// A standing rule: every position older than [maxMinutesOpen] gets
/// force-closed on its own, independently of the basket's total profit.
class SetTimeExitRulePayload {
  const SetTimeExitRulePayload({required this.enabled, this.maxMinutesOpen});

  final bool enabled;
  final int? maxMinutesOpen;

  Map<String, Object?> toJson() => {
        'enabled': enabled,
        if (maxMinutesOpen != null) 'maxMinutesOpen': maxMinutesOpen,
      };
}
