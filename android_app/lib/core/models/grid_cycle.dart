/// Mirrors the EA's GRID_CYCLE broadcast (StrategyXGrid.mqh's SendGridCycle):
/// one Scalp Grid cycle finished, either on its own profit target or on its
/// give-back lock.
///
/// Emitted at the moment the grid is verifiably empty of both positions and
/// pending orders, not when the close was ordered -- closes are async, so a
/// figure taken at order time would be a floating number rather than what the
/// cycle actually banked.
///
/// Fired for *every* completed cycle, including the last one
/// ([cyclesRemaining] == 0, where no recycle follows), so a finished Scalp
/// Grid announces itself rather than just going quiet.
class GridCycle {
  const GridCycle({
    required this.deployId,
    required this.gridId,
    required this.cycle,
    required this.cyclesTotal,
    required this.reason,
    required this.realizedProfit,
    required this.peakProfit,
    required this.cyclesRemaining,
    required this.timestamp,
  });

  factory GridCycle.fromJson(Map<String, dynamic> json) {
    return GridCycle(
      deployId: json['deployId'] as String? ?? '',
      gridId: (json['gridId'] as num?)?.toInt() ?? 0,
      cycle: (json['cycle'] as num?)?.toInt() ?? 0,
      cyclesTotal: (json['cyclesTotal'] as num?)?.toInt() ?? 0,
      reason: GridCycleReason.fromWireValue(json['reason'] as String?),
      realizedProfit: (json['realizedProfit'] as num?)?.toDouble() ?? 0,
      peakProfit: (json['peakProfit'] as num?)?.toDouble() ?? 0,
      cyclesRemaining: (json['cyclesRemaining'] as num?)?.toInt() ?? 0,
      timestamp: (json['timestamp'] as num?)?.toInt() ?? 0,
    );
  }

  /// The grid's deployId -- the same orderId SET_RUNNER_ISOLATION and
  /// RESET_ZONE address this grid by.
  final String deployId;

  /// The EA's internal grid id (StrategyXGrid.mqh's g_gridSeq), carried for
  /// log correlation rather than display.
  final int gridId;

  /// 1-based number of the cycle that just finished.
  final int cycle;

  /// Total cycles this deploy was armed for (the payload's `gridCycles`).
  final int cyclesTotal;

  final GridCycleReason reason;

  /// Combined P&L of the grid (profit + swap + commission) as measured on the
  /// sweep before the close was ordered.
  final double realizedProfit;

  /// Highest combined P&L this cycle reached -- what the give-back lock was
  /// trailing.
  final double peakProfit;

  /// Cycles left after this one. 0 means the grid is finished and will not
  /// re-arm.
  final int cyclesRemaining;

  final int timestamp;

  /// True when this was the final cycle, so the UI can say "done" rather than
  /// leaving the trader waiting for a re-arm that is never coming.
  bool get isFinalCycle => cyclesRemaining <= 0;
}

/// Which exit ended a Scalp Grid cycle. Unlike a stop-out or a manual
/// CLOSE_ALL -- neither of which produces a GRID_CYCLE at all -- both of these
/// are the grid closing itself on purpose, and both are what allows a recycle.
enum GridCycleReason {
  /// The grid's own combined floating P&L reached its `gridTpPercent` target.
  target('TARGET'),

  /// The give-back lock fired: the grid had armed past `gridTrailArmPercent`
  /// and then gave back `gridTrailGiveBackPercent` of its peak.
  trail('TRAIL');

  const GridCycleReason(this.wireValue);

  final String wireValue;

  /// Defaults to [target] for an unrecognised value rather than throwing --
  /// same defensive stance the rest of the EA-broadcast models take, since a
  /// display string is never worth dropping a whole message over.
  static GridCycleReason fromWireValue(String? value) {
    for (final reason in GridCycleReason.values) {
      if (reason.wireValue == value) return reason;
    }
    return GridCycleReason.target;
  }
}
