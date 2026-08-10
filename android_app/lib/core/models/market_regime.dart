/// Ranging ("Grid Safe") vs. Trending ("Grid Danger") classification from
/// the EA's Smart Market Regime Analyzer (mt5_ea/MarketRegimeAnalyzer.mqh).
enum MarketRegime {
  ranging('RANGING'),
  trending('TRENDING');

  const MarketRegime(this.wireValue);

  final String wireValue;

  static MarketRegime? fromWireValue(String? value) {
    for (final regime in MarketRegime.values) {
      if (regime.wireValue == value) return regime;
    }
    return null;
  }
}

/// The signed SMA slope's sign (Phase 4 Price and Trend Alerts), independent
/// of [MarketRegime] -- see MarketRegimeAnalyzer.mqh's header comment. Null
/// on a cached/replayed payload from before this field existed.
enum RegimeDirection {
  up('UP'),
  down('DOWN'),
  flat('FLAT');

  const RegimeDirection(this.wireValue);

  final String wireValue;

  static RegimeDirection? fromWireValue(String? value) {
    for (final direction in RegimeDirection.values) {
      if (direction.wireValue == value) return direction;
    }
    return null;
  }
}

/// Mirrors the EA's MARKET_REGIME broadcast (Phase 13 Smart Market Regime
/// Detection): sent once per new candle close on the EA's attached chart
/// symbol/timeframe. Drives the Smart Analysis Panel's Market Regime Badge
/// (smart_analysis_panel.dart) and the Auto-Grid Suggestion, whose Grid
/// Step is computed app-side as `atr * 1.5`.
class MarketRegimeStatus {
  const MarketRegimeStatus({
    required this.symbol,
    required this.regime,
    required this.adx,
    required this.atr,
    required this.smaSlopePips,
    required this.timestamp,
    this.direction,
  });

  factory MarketRegimeStatus.fromJson(Map<String, dynamic> json) {
    return MarketRegimeStatus(
      symbol: json['symbol'] as String? ?? '',
      regime: MarketRegime.fromWireValue(json['regime'] as String?) ?? MarketRegime.ranging,
      adx: (json['adx'] as num?)?.toDouble() ?? 0,
      atr: (json['atr'] as num?)?.toDouble() ?? 0,
      smaSlopePips: (json['smaSlopePips'] as num?)?.toDouble() ?? 0,
      timestamp: json['timestamp'] as int? ?? 0,
      direction: RegimeDirection.fromWireValue(json['direction'] as String?),
    );
  }

  final String symbol;
  final MarketRegime regime;
  final double adx;
  final double atr;
  final double smaSlopePips;
  final int timestamp;

  /// Null when the EA/bridge that produced this reading predates the
  /// direction field -- the trendFlip evaluator treats that as "no reading".
  final RegimeDirection? direction;

  bool get isSafeForGrid => regime == MarketRegime.ranging;
}
