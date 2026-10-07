/// Mirrors the EA's STRATEGY_DEPLOYS_STATUS broadcast (StrategyS_Swing.mqh's
/// SendStrategyDeploysStatus): every standing Strategy N / Strategy S deploy
/// the EA is running. Current state, not an event -- the bridge caches and
/// replays it on connect, and an empty [deploys] list means nothing is
/// deployed. Carries no ticket by design.
class StrategyDeploysStatus {
  const StrategyDeploysStatus({required this.deploys, required this.timestamp});

  factory StrategyDeploysStatus.fromJson(Map<String, dynamic> json) {
    final raw = json['deploys'];
    final deploys = <StrategyDeployStatus>[];
    if (raw is List) {
      for (final entry in raw) {
        if (entry is Map<String, dynamic>) {
          final parsed = StrategyDeployStatus.tryParse(entry);
          if (parsed != null) deploys.add(parsed);
        }
      }
    }
    return StrategyDeploysStatus(deploys: deploys, timestamp: (json['timestamp'] as num?)?.toInt() ?? 0);
  }

  final List<StrategyDeployStatus> deploys;
  final int timestamp;
}

/// Which standing strategy a deploy runs. [unknown] keeps a deploy from a
/// newer EA build visible (it can still be stopped) rather than dropped.
enum StandingStrategyKind {
  nightScalp('NIGHT_SCALP', 'Night Scalp'),
  swing('SWING', 'Swing'),
  unknown('', 'Strategy');

  const StandingStrategyKind(this.wireValue, this.label);
  final String wireValue;
  final String label;

  static StandingStrategyKind fromWire(String? value) =>
      values.firstWhere((k) => k != unknown && k.wireValue == value, orElse: () => unknown);
}

/// One deploy's state. Unknown `state` strings from a newer EA are kept
/// verbatim rather than mapped to a guess.
class StrategyDeployStatus {
  const StrategyDeployStatus({
    required this.deployId,
    required this.strategy,
    required this.symbol,
    required this.state,
    required this.tradesToday,
    this.lastReason,
  });

  /// Null when the entry lacks a deployId -- without one it can't be stopped.
  static StrategyDeployStatus? tryParse(Map<String, dynamic> json) {
    final deployId = json['deployId'];
    if (deployId is! String || deployId.isEmpty) return null;
    final reason = json['lastReason'];
    return StrategyDeployStatus(
      deployId: deployId,
      strategy: StandingStrategyKind.fromWire(json['strategy'] as String?),
      symbol: json['symbol'] as String? ?? '',
      state: json['state'] as String? ?? 'IDLE',
      tradesToday: (json['tradesToday'] as num?)?.toInt() ?? 0,
      lastReason: reason is String && reason.isNotEmpty ? reason : null,
    );
  }

  final String deployId;
  final StandingStrategyKind strategy;
  final String symbol;

  /// IDLE, IN_POSITION, OUT_OF_SESSION or BLOCKED.
  final String state;
  final int tradesToday;
  final String? lastReason;

  /// Human-readable state for the dashboard card.
  String get stateLabel => switch (state) {
        'IDLE' => 'Watching',
        'IN_POSITION' => 'In a trade',
        'OUT_OF_SESSION' => 'Outside session',
        'BLOCKED' => 'Blocked',
        _ => state,
      };
}
