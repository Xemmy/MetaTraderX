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

/// What a SCALE_OUT actually did (mt5_ea/BasketManager.mqh's HandleScaleOut,
/// via SendLine(BuildEnvelope("SCALE_OUT_RESULT", ...))). The command's ACK
/// ("Scaled out") only means the request reached the terminal -- it fires
/// the same way whether every matched position closed or every one was
/// skipped (e.g. already sitting at the broker's volume minimum). This is
/// the real outcome, sent once per SCALE_OUT.
class ScaleOutResultPayload {
  const ScaleOutResultPayload({
    required this.percent,
    required this.matched,
    required this.submitted,
    required this.belowMinimum,
    required this.submitFailed,
    required this.timestamp,
  });

  factory ScaleOutResultPayload.fromJson(Map<String, dynamic> json) {
    return ScaleOutResultPayload(
      percent: (json['percent'] as num?)?.toDouble() ?? 0,
      matched: (json['matched'] as num?)?.toInt() ?? 0,
      submitted: (json['submitted'] as num?)?.toInt() ?? 0,
      belowMinimum: (json['belowMinimum'] as num?)?.toInt() ?? 0,
      submitFailed: (json['submitFailed'] as num?)?.toInt() ?? 0,
      timestamp: (json['timestamp'] as num?)?.toInt() ?? 0,
    );
  }

  final double percent;

  /// Positions the Basket Command Scope (and rescue-adoption filter) let
  /// this SCALE_OUT act on at all. Always equals
  /// `submitted + belowMinimum + submitFailed`.
  final int matched;

  /// Of [matched], how many were actually queued to the broker.
  final int submitted;

  /// Of [matched], the broker reports no usable volume minimum for the
  /// symbol, so there was no safe volume to close at all.
  final int belowMinimum;

  /// Of [matched], the broker rejected the close request itself.
  final int submitFailed;
  final int timestamp;

  /// What the toast should say, since "Scaled out" is not always true.
  String get summary {
    if (matched == 0) return 'No positions in scope -- nothing to scale out';
    if (submitted == 0) {
      return belowMinimum > 0 && submitFailed == 0
          ? 'Nothing scaled out -- $belowMinimum position(s) already at the broker minimum'
          : 'Nothing scaled out -- every position was skipped or refused';
    }
    final parts = <String>['$submitted submitted'];
    if (belowMinimum > 0) parts.add('$belowMinimum at broker minimum');
    if (submitFailed > 0) parts.add('$submitFailed failed');
    return 'Scaled out: ${parts.join(', ')}';
  }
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

/// What a REDUCE_POSITION actually did (mt5_ea/BasketManager.mqh's
/// HandleReducePosition, via SendReducePositionResult). The command's ACK
/// ("Position reduced") only means the request reached the terminal -- it
/// fires the same way whether the leg actually closed or was refused/skipped
/// outright. This is the real outcome, sent once per REDUCE_POSITION.
enum ReducePositionStatus {
  submitted,
  belowMinimum,
  submitFailed,
  notFound,
  refusedScope,
  /// An EA build older than this feature, or a malformed frame -- kept
  /// distinct from the known statuses so the UI can fall back to the plain
  /// ACK wording instead of asserting something false.
  unknown;

  static ReducePositionStatus fromWire(String? raw) {
    switch (raw) {
      case 'SUBMITTED':
        return ReducePositionStatus.submitted;
      case 'BELOW_MINIMUM':
        return ReducePositionStatus.belowMinimum;
      case 'SUBMIT_FAILED':
        return ReducePositionStatus.submitFailed;
      case 'NOT_FOUND':
        return ReducePositionStatus.notFound;
      case 'REFUSED_SCOPE':
        return ReducePositionStatus.refusedScope;
      default:
        return ReducePositionStatus.unknown;
    }
  }
}

class ReducePositionResultPayload {
  const ReducePositionResultPayload({
    required this.ticket,
    required this.percent,
    required this.status,
    required this.timestamp,
  });

  factory ReducePositionResultPayload.fromJson(Map<String, dynamic> json) {
    return ReducePositionResultPayload(
      ticket: (json['ticket'] as num?)?.toInt() ?? 0,
      percent: (json['percent'] as num?)?.toDouble() ?? 0,
      status: ReducePositionStatus.fromWire(json['status'] as String?),
      timestamp: (json['timestamp'] as num?)?.toInt() ?? 0,
    );
  }

  final int ticket;
  final double percent;
  final ReducePositionStatus status;
  final int timestamp;

  /// What the toast should say, since "Position reduced" is not always true.
  String get summary {
    switch (status) {
      case ReducePositionStatus.submitted:
        return 'Position #$ticket reduced by ${percent.toStringAsFixed(1)}%';
      case ReducePositionStatus.belowMinimum:
        return 'Position #$ticket not reduced -- no usable broker volume minimum for this symbol';
      case ReducePositionStatus.submitFailed:
        return 'Position #$ticket not reduced -- the broker rejected the close';
      case ReducePositionStatus.notFound:
        return 'Position #$ticket was already closed';
      case ReducePositionStatus.refusedScope:
        return 'Position #$ticket is outside the current basket command scope';
      case ReducePositionStatus.unknown:
        return 'Position #$ticket reduce request sent';
    }
  }
}

/// One-shot: fully closes exactly [tickets] -- the per-pair "Close Top /
/// Bottom N" control's command. The app picks the tickets (ranked by entry
/// price) and shows them before sending; the EA closes those and never
/// re-ranks, so a leg that filled in the meantime is never closed by
/// surprise. [reason] is a log label only.
class ClosePositionsPayload {
  const ClosePositionsPayload({required this.tickets, this.reason});

  final List<int> tickets;
  final String? reason;

  Map<String, Object?> toJson() => {
        'tickets': tickets,
        if (reason != null) 'reason': reason,
      };
}

/// What a CLOSE_POSITIONS actually did (mt5_ea/BasketManager.mqh's
/// HandleClosePositions). The command's ACK only means the request reached
/// the terminal; this is the real outcome, sent once per CLOSE_POSITIONS.
/// [requested] always equals the sum of the other five counts.
class ClosePositionsResultPayload {
  const ClosePositionsResultPayload({
    required this.requested,
    required this.submitted,
    required this.notFound,
    required this.refusedScope,
    required this.skippedRescue,
    required this.submitFailed,
    required this.timestamp,
  });

  factory ClosePositionsResultPayload.fromJson(Map<String, dynamic> json) {
    return ClosePositionsResultPayload(
      requested: (json['requested'] as num?)?.toInt() ?? 0,
      submitted: (json['submitted'] as num?)?.toInt() ?? 0,
      notFound: (json['notFound'] as num?)?.toInt() ?? 0,
      refusedScope: (json['refusedScope'] as num?)?.toInt() ?? 0,
      skippedRescue: (json['skippedRescue'] as num?)?.toInt() ?? 0,
      submitFailed: (json['submitFailed'] as num?)?.toInt() ?? 0,
      timestamp: (json['timestamp'] as num?)?.toInt() ?? 0,
    );
  }

  final int requested;

  /// Queued to the broker.
  final int submitted;

  /// Already closed by the time the command ran -- never retargeted.
  final int notFound;

  /// Outside the Basket Command Scope.
  final int refusedScope;

  /// Adopted by a live rescue, so skipped to keep the hedge from going naked.
  final int skippedRescue;

  /// The broker rejected the close request itself.
  final int submitFailed;
  final int timestamp;

  /// What the toast should say, since the ACK alone says nothing of outcome.
  String get summary {
    final skipped = <String>[
      if (notFound > 0) '$notFound already closed',
      if (refusedScope > 0) '$refusedScope out of scope',
      if (skippedRescue > 0) '$skippedRescue under rescue',
      if (submitFailed > 0) '$submitFailed failed',
    ];
    if (submitted == 0) {
      return skipped.isEmpty ? 'Nothing closed' : 'Nothing closed -- ${skipped.join(', ')}';
    }
    final head = 'Closed $submitted of $requested position(s)';
    return skipped.isEmpty ? head : '$head -- ${skipped.join(', ')}';
  }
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
