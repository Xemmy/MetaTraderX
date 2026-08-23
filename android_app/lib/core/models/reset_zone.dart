/// Manually clears the EA's per-grid Zone Exhaustion Guard state (matches
/// vps_bridge's RESET_ZONE schema, src/schemas/resetZone.schema.ts). Given
/// [level], resets just that one grid level; omitted, resets every
/// currently-exhausted level in the grid. The EA immediately resubmits a
/// fresh pending order at each level actually reset.
class ResetZonePayload {
  const ResetZonePayload({required this.orderId, this.level});

  final String orderId;
  final int? level;

  Map<String, Object?> toJson() => {
        'orderId': orderId,
        if (level != null) 'level': level,
      };
}

/// What a RESET_ZONE actually did (mt5_ea/StrategyXGrid.mqh's HandleResetZone,
/// via SendLine(BuildEnvelope("RESET_ZONE_RESULT", ...))). The command's ACK
/// ("Zone guard reset") only means the request reached the terminal -- it
/// fires the same way whether or not anything was exhausted. This is the
/// real outcome, sent once per RESET_ZONE.
class ResetZoneResultPayload {
  const ResetZoneResultPayload({
    required this.deployId,
    required this.level,
    required this.resetCount,
    required this.timestamp,
  });

  factory ResetZoneResultPayload.fromJson(Map<String, dynamic> json) {
    final rawLevel = (json['level'] as num?)?.toInt();
    return ResetZoneResultPayload(
      deployId: json['deployId'] as String? ?? '',
      level: rawLevel == null || rawLevel < 0 ? null : rawLevel,
      resetCount: (json['resetCount'] as num?)?.toInt() ?? 0,
      timestamp: (json['timestamp'] as num?)?.toInt() ?? 0,
    );
  }

  final String deployId;

  /// Null when the request targeted every exhausted level in the grid.
  final int? level;

  /// How many levels were actually reset and re-armed; 0 means nothing was
  /// exhausted -- the request was a no-op.
  final int resetCount;
  final int timestamp;

  /// What the toast should say, since "Zone guard reset" is not always true.
  String get summary {
    if (resetCount == 0) {
      return level == null
          ? 'No levels were exhausted -- nothing to reset'
          : 'Level $level was not exhausted -- nothing to reset';
    }
    return resetCount == 1 ? 'Reset 1 exhausted level' : 'Reset $resetCount exhausted levels';
  }
}
