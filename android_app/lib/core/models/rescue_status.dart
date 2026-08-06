/// RESCUE_STATUS: what every running Rescue Hedge is doing right now.
///
/// EA -> bridge -> app only (RescueHedge.mqh's SendRescueStatus), broadcast
/// on the same cadence as BASKET_STATUS and again on every state change.
library;

/// Where a rescue is in its lifecycle.
enum RescueState {
  idle('IDLE'),

  /// Adopted and watching, but no hedge is live -- either the first one
  /// hasn't opened yet, or the last one was banked and the rescue is
  /// waiting for price to move back before re-hedging.
  armed('ARMED'),

  /// A hedge has been submitted and the EA is waiting for confirmation.
  hedging('HEDGING'),

  /// The hedge is live and the pair is frozen.
  frozen('FROZEN'),

  /// Flattening. Either the target was reached or the rescue gave up.
  closing('CLOSING'),

  aborted('ABORTED'),
  done('DONE');

  const RescueState(this.wireValue);

  final String wireValue;

  static RescueState fromWire(String? value) {
    for (final state in RescueState.values) {
      if (state.wireValue == value) return state;
    }
    return RescueState.idle;
  }

  /// Whether this rescue is still doing something, as opposed to having
  /// finished. Terminal rescues stop being reported, so this is mostly a
  /// guard for a status frame that crosses a state change.
  bool get isLive =>
      this == RescueState.armed ||
      this == RescueState.hedging ||
      this == RescueState.frozen ||
      this == RescueState.closing;
}

/// One running rescue.
class RescueEntry {
  const RescueEntry({
    required this.rescueId,
    required this.hostTicket,
    required this.hedgeTicket,
    required this.symbol,
    required this.state,
    required this.hostIsBuy,
    required this.hostVolume,
    required this.hedgeVolume,
    required this.bankedProfit,
    required this.hostFloating,
    required this.hedgeFloating,
    required this.net,
    required this.baselineNet,
    required this.netTarget,
    required this.cycles,
    required this.maxCycles,
    required this.hedgesOpened,
  });

  factory RescueEntry.fromJson(Map<String, dynamic> json) {
    double num_(String key) => (json[key] as num?)?.toDouble() ?? 0;
    int int_(String key) => (json[key] as num?)?.toInt() ?? 0;
    return RescueEntry(
      rescueId: json['rescueId'] as String? ?? '',
      hostTicket: int_('hostTicket'),
      hedgeTicket: int_('hedgeTicket'),
      symbol: json['symbol'] as String? ?? '',
      state: RescueState.fromWire(json['state'] as String?),
      hostIsBuy: json['hostIsBuy'] as bool? ?? true,
      hostVolume: num_('hostVolume'),
      hedgeVolume: num_('hedgeVolume'),
      bankedProfit: num_('bankedProfit'),
      hostFloating: num_('hostFloating'),
      hedgeFloating: num_('hedgeFloating'),
      net: num_('net'),
      baselineNet: num_('baselineNet'),
      netTarget: num_('netTarget'),
      cycles: int_('cycles'),
      maxCycles: int_('maxCycles'),
      hedgesOpened: int_('hedgesOpened'),
    );
  }

  final String rescueId;
  final int hostTicket;

  /// 0 when no hedge is currently live.
  final int hedgeTicket;
  final String symbol;
  final RescueState state;
  final bool hostIsBuy;
  final double hostVolume;
  final double hedgeVolume;

  /// Realized P&L banked from closed hedge legs so far, costs included.
  final double bankedProfit;
  final double hostFloating;
  final double hedgeFloating;

  /// bankedProfit + hostFloating + hedgeFloating. The one number the exit
  /// and the abort both judge.
  final double net;

  /// What [net] was when the rescue was armed.
  final double baselineNet;

  /// The [net] at which both sides close. 0 = flat.
  final double netTarget;

  final int cycles;
  final int maxCycles;
  final int hedgesOpened;

  /// Whether the hedge is currently live, i.e. the pair is frozen.
  bool get isFrozen => hedgeTicket != 0;

  /// How far the rescue has come, from where it started toward its target,
  /// clamped to 0..1. Null when the rescue armed at or above its target,
  /// where "progress" has no meaning.
  double? get progress {
    final span = netTarget - baselineNet;
    if (span <= 0) return null;
    return ((net - baselineNet) / span).clamp(0.0, 1.0);
  }

  /// What still has to be earned to reach the target. Negative once there.
  double get remaining => netTarget - net;
}

class RescueStatusPayload {
  const RescueStatusPayload({
    required this.rescues,
    required this.hedgingSupported,
    required this.timestamp,
  });

  factory RescueStatusPayload.fromJson(Map<String, dynamic> json) {
    final raw = json['rescues'];
    return RescueStatusPayload(
      rescues: raw is List
          ? raw.map((r) => RescueEntry.fromJson((r as Map).cast<String, dynamic>())).toList()
          : const [],
      hedgingSupported: json['hedgingSupported'] as bool? ?? false,
      timestamp: (json['timestamp'] as num?)?.toInt() ?? 0,
    );
  }

  final List<RescueEntry> rescues;

  /// Whether this account can hold opposite positions at all.
  final bool hedgingSupported;
  final int timestamp;
}

/// A RESCUE_HEDGE the EA refused, with the reason it gave.
class RescueRejectedPayload {
  const RescueRejectedPayload({
    required this.rescueId,
    required this.ticket,
    required this.reason,
    required this.timestamp,
  });

  factory RescueRejectedPayload.fromJson(Map<String, dynamic> json) => RescueRejectedPayload(
        rescueId: json['rescueId'] as String? ?? '',
        ticket: (json['ticket'] as num?)?.toInt() ?? 0,
        reason: json['reason'] as String? ?? 'The EA refused the rescue.',
        timestamp: (json['timestamp'] as num?)?.toInt() ?? 0,
      );

  final String rescueId;
  final int ticket;
  final String reason;
  final int timestamp;
}
