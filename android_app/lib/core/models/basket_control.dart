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
