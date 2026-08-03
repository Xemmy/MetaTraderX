/// Mirrors the EA's GRID_WARNING broadcast (StrategyXGrid.mqh's
/// SendGridWarning): fired once per touch when price reaches a Dormant /
/// Pending grid's range but the regime re-check still says the market is
/// trending, so the grid stays parked rather than activating.
///
/// Purely informational -- it explains *why* a grid that looks ready still
/// hasn't placed any legs. The trader's way past it is the Trade Anyway
/// override (ACTIVATE_DORMANT_GRID), not waiting for another warning.
class GridWarning {
  const GridWarning({
    required this.deployId,
    required this.reason,
    required this.adx,
    required this.timestamp,
  });

  factory GridWarning.fromJson(Map<String, dynamic> json) {
    return GridWarning(
      deployId: json['deployId'] as String? ?? '',
      reason: json['reason'] as String? ?? 'Grid deployment paused',
      adx: (json['adx'] as num?)?.toDouble() ?? 0,
      timestamp: json['timestamp'] as int? ?? 0,
    );
  }

  final String deployId;
  final String reason;

  /// The ADX reading at the moment of the re-check -- what kept the grid
  /// parked. Compare against the EA's InpRegimeAdxTrendThreshold (25 by
  /// default).
  final double adx;
  final int timestamp;
}
