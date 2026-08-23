/// PROFIT_CYCLE_STATUS: what every running Profit Cycle is doing right now.
///
/// EA -> bridge -> app only (ProfitCycle.mqh's SendProfitCycleStatus),
/// broadcast on the same cadence as BASKET_STATUS and again on every state
/// change.
library;

/// Where a cycle is in its lifecycle.
enum ProfitCycleState {
  idle('IDLE'),

  /// Scalping and shaving.
  running('RUNNING'),

  /// Winding down; open scalps being closed.
  stopping('STOPPING'),

  /// Terminal: the target position is fully gone.
  done('DONE'),

  /// Terminal: gave up -- the scalp-loss limit, the kill switch, or the
  /// trader stopping it.
  aborted('ABORTED');

  const ProfitCycleState(this.wireValue);

  final String wireValue;

  static ProfitCycleState fromWire(String? value) {
    for (final state in ProfitCycleState.values) {
      if (state.wireValue == value) return state;
    }
    return ProfitCycleState.idle;
  }

  /// Whether this cycle is still doing something. Terminal cycles stop
  /// being reported, so this mostly guards a frame crossing a state change.
  bool get isLive => this == ProfitCycleState.running || this == ProfitCycleState.stopping;
}

/// One running cycle.
class ProfitCycleEntry {
  const ProfitCycleEntry({
    required this.cycleId,
    required this.targetTicket,
    required this.symbol,
    required this.state,
    required this.targetIsBuy,
    required this.targetVolumeAtStart,
    required this.targetVolumeNow,
    required this.shavedVolume,
    required this.lossRealized,
    required this.scalpPnl,
    required this.netCashEffect,
    required this.creditBuffer,
    required this.equityBuffer,
    required this.scalpsOpened,
    required this.scalpsWon,
    required this.scalpsLost,
    required this.openScalps,
    required this.reinvestmentRatio,
    required this.maxScalpLossMoney,
    this.stallReason,
  });

  factory ProfitCycleEntry.fromJson(Map<String, dynamic> json) {
    double num_(String key) => (json[key] as num?)?.toDouble() ?? 0;
    int int_(String key) => (json[key] as num?)?.toInt() ?? 0;
    final rawStallReason = json['stallReason'] as String? ?? '';
    return ProfitCycleEntry(
      cycleId: json['cycleId'] as String? ?? '',
      targetTicket: int_('targetTicket'),
      symbol: json['symbol'] as String? ?? '',
      state: ProfitCycleState.fromWire(json['state'] as String?),
      targetIsBuy: json['targetIsBuy'] as bool? ?? true,
      targetVolumeAtStart: num_('targetVolumeAtStart'),
      targetVolumeNow: num_('targetVolumeNow'),
      shavedVolume: num_('shavedVolume'),
      lossRealized: num_('lossRealized'),
      scalpPnl: num_('scalpPnl'),
      netCashEffect: num_('netCashEffect'),
      creditBuffer: num_('creditBuffer'),
      equityBuffer: num_('equityBuffer'),
      scalpsOpened: int_('scalpsOpened'),
      scalpsWon: int_('scalpsWon'),
      scalpsLost: int_('scalpsLost'),
      openScalps: int_('openScalps'),
      reinvestmentRatio: num_('reinvestmentRatio'),
      maxScalpLossMoney: num_('maxScalpLossMoney'),
      stallReason: rawStallReason.isEmpty ? null : rawStallReason,
    );
  }

  final String cycleId;

  /// The losing position being shaved.
  final int targetTicket;
  final String symbol;
  final ProfitCycleState state;
  final bool targetIsBuy;

  /// Volume when the cycle started -- the denominator for "shaved X of Y".
  final double targetVolumeAtStart;
  final double targetVolumeNow;

  /// Lots closed off the target so far.
  final double shavedVolume;

  /// Cash those closes converted from floating loss into realized loss.
  final double lossRealized;

  /// Cumulative scalp P&L: wins AND losses, commission and swap included.
  final double scalpPnl;

  /// `scalpPnl - lossRealized`. **The** number this feature is judged by.
  ///
  /// Reported by the EA rather than derived here, and it must never be
  /// shown without: [shavedVolume] alone reads as progress even while the
  /// account goes backwards, because a cycle whose scalps lose money still
  /// accumulates shaved volume from its wins.
  final double netCashEffect;

  /// Post-ratio cash held back because it does not yet buy a whole lot step.
  final double creditBuffer;

  /// The withheld remainder of each scalp, cumulative -- a real equity gain.
  final double equityBuffer;

  final int scalpsOpened;
  final int scalpsWon;
  final int scalpsLost;
  final int openScalps;

  /// Snapshotted at START, so this is what THIS cycle is really using --
  /// not whatever the EA's current default happens to be.
  final double reinvestmentRatio;

  /// 0 means no automatic abort, and the UI has to say so rather than
  /// implying one exists.
  final double maxScalpLossMoney;

  /// Why no scalp is opening right now -- ADX blocking entry, the
  /// kill-switch, M5 history/ATR not loaded yet, or the broker minimum
  /// volume. Null when nothing is blocking entry. Free text, same as the
  /// rejection payloads: display only, never branch on it.
  ///
  /// Without this a stalled cycle read as `RUNNING · 0 scalps open · Net so
  /// far 0.00` indefinitely, with the real reason going only to the VPS log.
  final String? stallReason;

  bool get hasAutomaticAbort => maxScalpLossMoney > 0;

  /// How much of the original position has been shaved away, 0..1. Null
  /// when the starting volume is unknown, where "progress" has no meaning.
  double? get progress {
    if (targetVolumeAtStart <= 0) return null;
    return (shavedVolume / targetVolumeAtStart).clamp(0.0, 1.0);
  }

  /// Whether the cycle is currently costing more than it has recovered.
  ///
  /// Not the same as "failing" -- an early cycle is often briefly negative
  /// on spread -- but it is the state the UI must not dress up as progress.
  bool get isUnderwater => netCashEffect < 0;
}

class ProfitCycleStatusPayload {
  const ProfitCycleStatusPayload({
    required this.cycles,
    required this.hedgingSupported,
    required this.timestamp,
  });

  factory ProfitCycleStatusPayload.fromJson(Map<String, dynamic> json) {
    final raw = json['cycles'];
    return ProfitCycleStatusPayload(
      cycles: raw is List
          ? raw.map((c) => ProfitCycleEntry.fromJson((c as Map).cast<String, dynamic>())).toList()
          : const [],
      hedgingSupported: json['hedgingSupported'] as bool? ?? false,
      timestamp: (json['timestamp'] as num?)?.toInt() ?? 0,
    );
  }

  final List<ProfitCycleEntry> cycles;

  /// Whether this account can hold opposite positions at all.
  final bool hedgingSupported;
  final int timestamp;
}

/// A START_PROFIT_CYCLE the EA refused, with the reason it gave.
class ProfitCycleRejectedPayload {
  const ProfitCycleRejectedPayload({
    required this.cycleId,
    required this.ticket,
    required this.reason,
    required this.timestamp,
  });

  factory ProfitCycleRejectedPayload.fromJson(Map<String, dynamic> json) => ProfitCycleRejectedPayload(
        cycleId: json['cycleId'] as String? ?? '',
        ticket: (json['ticket'] as num?)?.toInt() ?? 0,
        reason: json['reason'] as String? ?? 'The EA refused the profit cycle.',
        timestamp: (json['timestamp'] as num?)?.toInt() ?? 0,
      );

  final String cycleId;
  final int ticket;
  final String reason;
  final int timestamp;
}
