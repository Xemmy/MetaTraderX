/// Mirrors the `symbol` block the EA attaches to every ACCOUNT_INFO
/// broadcast (BridgeEA.mq5's `BuildAccountInfoJson`) -- specs for the EA's
/// own attached chart symbol. Also the shape of a standalone SYMBOL_INFO
/// broadcast (Multi-Symbol Price Streaming, BridgeEA.mq5's
/// `BuildSymbolInfoJson`), which carries the same fields for any symbol this
/// app asked the EA to watch via SUBSCRIBE_SYMBOLS -- see
/// [AccountSnapshot.symbolInfoBySymbol].
class SymbolInfo {
  const SymbolInfo({
    required this.name,
    required this.digits,
    required this.point,
    required this.tickValue,
    required this.tickSize,
    required this.volumeMin,
    required this.volumeMax,
    required this.volumeStep,
    required this.spreadPoints,
    required this.contractSize,
    this.stopsLevelPoints,
  });

  factory SymbolInfo.fromJson(Map<String, dynamic> json) {
    return SymbolInfo(
      name: json['name'] as String,
      digits: json['digits'] as int,
      point: (json['point'] as num).toDouble(),
      tickValue: (json['tickValue'] as num).toDouble(),
      tickSize: (json['tickSize'] as num).toDouble(),
      volumeMin: (json['volumeMin'] as num).toDouble(),
      volumeMax: (json['volumeMax'] as num).toDouble(),
      volumeStep: (json['volumeStep'] as num).toDouble(),
      spreadPoints: json['spreadPoints'] as int,
      contractSize: (json['contractSize'] as num).toDouble(),
      stopsLevelPoints: json['stopsLevelPoints'] as int?,
    );
  }

  final String name;
  final int digits;

  /// The symbol's minimum price increment -- the raw platform unit, not
  /// what a trader means by "pip". Prefer [pipSize] for any distance a
  /// trader reasons about (stop-loss, take-profit, quick-set offsets).
  final double point;
  final double tickValue;
  final double tickSize;
  final double volumeMin;
  final double volumeMax;
  final double volumeStep;
  final int spreadPoints;
  final double contractSize;

  /// SYMBOL_TRADE_STOPS_LEVEL: the broker's minimum distance, in points,
  /// between an order's price and its stop. Null against an EA build older
  /// than 4.20; callers treat that as 0 and let the broker refuse an order
  /// that turns out too close.
  final int? stopsLevelPoints;

  /// Broker digit normalizer: the price size of "1 pip" for this symbol,
  /// same real-world distance regardless of whether the broker quotes 2/4
  /// or 3/5 decimal digits (Exness-style 5-digit majors/3-digit JPY pairs
  /// vs. FTMO-style 4-digit/2-digit) -- 10 points on a 3/5-digit symbol,
  /// 1 point on a 2/4-digit symbol. Mirrors BridgeEA.mq5's PipSize()
  /// exactly; keep both in sync if this formula ever changes.
  double get pipSize => (digits == 3 || digits == 5) ? point * 10 : point;
}
