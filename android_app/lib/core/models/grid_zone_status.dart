/// One Zone Exhaustion Guard level, as reported by GRID_ZONE_STATUS
/// (mt5_ea/StrategyXGrid.mqh's SendGridZoneStatus). Wire-cased sibling of the
/// EA's disk-only BuildGridLevelJson (rearm_count/max_rearms/is_exhausted) --
/// that shape never reached the phone before this, which is what made
/// "Reset Zone" a blind button: no way to see which levels were exhausted,
/// how many, or how close any level was to its cap.
class GridLevelZoneState {
  const GridLevelZoneState({
    required this.levelId,
    required this.rearmCount,
    required this.maxRearms,
    required this.isExhausted,
  });

  factory GridLevelZoneState.fromJson(Map<String, dynamic> json) => GridLevelZoneState(
        levelId: (json['levelId'] as num?)?.toInt() ?? 0,
        rearmCount: (json['rearmCount'] as num?)?.toInt() ?? 0,
        maxRearms: (json['maxRearms'] as num?)?.toInt() ?? 0,
        isExhausted: json['isExhausted'] as bool? ?? false,
      );

  final int levelId;

  /// Total TP wins at this level so far, including the very first fill.
  final int rearmCount;

  /// From InpMaxZoneRearms at registration time.
  final int maxRearms;

  /// True once [rearmCount] reached [maxRearms] -- no further order is
  /// placed here until Reset Zone.
  final bool isExhausted;
}

/// One grid's Zone Exhaustion Guard levels, as reported by GRID_ZONE_STATUS.
class GridZoneDeployStatus {
  const GridZoneDeployStatus({required this.deployId, required this.gridId, required this.levels});

  factory GridZoneDeployStatus.fromJson(Map<String, dynamic> json) {
    final rawLevels = json['levels'] as List<dynamic>? ?? const [];
    return GridZoneDeployStatus(
      deployId: json['deployId'] as String? ?? '',
      gridId: (json['gridId'] as num?)?.toInt() ?? 0,
      levels: rawLevels.map((e) => GridLevelZoneState.fromJson(e as Map<String, dynamic>)).toList(),
    );
  }

  /// The grid's deployId, same orderId RESET_ZONE/SET_RUNNER_ISOLATION
  /// address it by.
  final String deployId;
  final int gridId;
  final List<GridLevelZoneState> levels;

  int get exhaustedCount => levels.where((l) => l.isExhausted).length;
}
