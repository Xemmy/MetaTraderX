/// Mirrors the `symbol` block the EA attaches to every ACCOUNT_INFO
/// broadcast (BridgeEA.mq5's `BuildAccountInfoJson`) -- specs for the
/// EA's own attached chart symbol only, not an arbitrary symbol.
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
    );
  }

  final String name;
  final int digits;

  /// The symbol's minimum price increment -- needed to convert a
  /// points-based stop-loss/take-profit distance into an absolute price.
  final double point;
  final double tickValue;
  final double tickSize;
  final double volumeMin;
  final double volumeMax;
  final double volumeStep;
  final int spreadPoints;
  final double contractSize;
}
