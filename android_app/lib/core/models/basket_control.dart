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

/// Arms/disarms Symbol Breakeven Auto-Close for ONE symbol -- contrast
/// [SetBasketTargetPayload], which is the whole basket. Once that symbol's
/// own floating profit clears the effective threshold, the EA closes every
/// position it owns on that symbol and disarms (one-shot).
///
/// The effective threshold is max([targetProfitMoney], the buffer):
/// [flatFloor]/[spreadMult]/[pctOfPrice] size the buffer -- optional
/// overrides of the EA's own compiled defaults, snapshotted into the arming
/// the moment it lands -- see mt5_ea/README.md's Symbol Breakeven
/// Auto-Close section for the buffer's shape and its honest limit: it makes
/// closing at a loss UNLIKELY AND BOUNDED under normal conditions, not
/// guaranteed impossible. [targetProfitMoney] is the trader's own $ target
/// for this symbol; it can only raise the trigger above the buffer, never
/// lower it below -- 0/absent means buffer-only.
class SetSymbolBreakevenClosePayload {
  const SetSymbolBreakevenClosePayload({
    required this.symbol,
    required this.enabled,
    this.flatFloor,
    this.spreadMult,
    this.pctOfPrice,
    this.targetProfitMoney,
  });

  final String symbol;
  final bool enabled;
  final double? flatFloor;
  final double? spreadMult;
  final double? pctOfPrice;
  final double? targetProfitMoney;

  Map<String, Object?> toJson() => {
        'symbol': symbol,
        'enabled': enabled,
        if (flatFloor != null) 'flatFloor': flatFloor,
        if (spreadMult != null) 'spreadMult': spreadMult,
        if (pctOfPrice != null) 'pctOfPrice': pctOfPrice,
        if (targetProfitMoney != null) 'targetProfitMoney': targetProfitMoney,
      };
}

/// Arms/disarms Symbol Breakeven SL-Lock for ONE symbol: once that symbol's
/// own floating profit clears [thresholdMoney], the EA moves the stop loss
/// of every winning leg it owns on that symbol to its own fee-inclusive
/// breakeven price -- and only that symbol, never the whole basket.
///
/// This is a DIFFERENT mechanism from the account-wide Global Basket
/// Breakeven setting (Settings screen, basket-wide threshold summed across
/// every symbol): this one is scoped to a single symbol with its own
/// threshold, set from that symbol's own card. Neither one ever closes a
/// position -- see [SetSymbolBreakevenClosePayload.targetProfitMoney] for
/// the control that actually closes.
///
/// Unlike Symbol Breakeven Auto-Close, this rule does not vanish once fired
/// -- the position is still open after its SL moves, so BASKET_STATUS keeps
/// reporting the armed symbol (with its lock latched) rather than dropping
/// it. Re-send with `enabled: true` to re-arm.
class SetSymbolBreakevenLockPayload {
  const SetSymbolBreakevenLockPayload({
    required this.symbol,
    required this.enabled,
    this.thresholdMoney,
  });

  final String symbol;
  final bool enabled;
  final double? thresholdMoney;

  Map<String, Object?> toJson() => {
        'symbol': symbol,
        'enabled': enabled,
        if (thresholdMoney != null) 'thresholdMoney': thresholdMoney,
      };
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
