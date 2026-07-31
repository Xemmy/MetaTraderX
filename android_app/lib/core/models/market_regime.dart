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
  });

  factory MarketRegimeStatus.fromJson(Map<String, dynamic> json) {
    return MarketRegimeStatus(
      symbol: json['symbol'] as String? ?? '',
      regime: MarketRegime.fromWireValue(json['regime'] as String?) ?? MarketRegime.ranging,
      adx: (json['adx'] as num?)?.toDouble() ?? 0,
      atr: (json['atr'] as num?)?.toDouble() ?? 0,
      smaSlopePips: (json['smaSlopePips'] as num?)?.toDouble() ?? 0,
      timestamp: json['timestamp'] as int? ?? 0,
    );
  }

  final String symbol;
  final MarketRegime regime;
  final double adx;
  final double atr;
  final double smaSlopePips;
  final int timestamp;

  bool get isSafeForGrid => regime == MarketRegime.ranging;
}
