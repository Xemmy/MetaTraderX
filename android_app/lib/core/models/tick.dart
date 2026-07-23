/// Mirrors the EA's TICK broadcast (mt5_ea/README.md): pushed from
/// `OnTick()` whenever bid/ask actually changes. Not one of vps_bridge's
/// three schema-validated message types -- the bridge forwards whatever
/// `type` the EA sends, so this rides the same channel without needing a
/// bridge-side schema change.
///
/// Only ever arrives for the EA's own attached chart symbol, not arbitrary
/// symbols -- there is no live price for a symbol the EA isn't watching.
class TickPayload {
  const TickPayload({
    required this.symbol,
    required this.bid,
    required this.ask,
    required this.spreadPoints,
    required this.timestamp,
  });

  factory TickPayload.fromJson(Map<String, dynamic> json) {
    return TickPayload(
      symbol: json['symbol'] as String,
      bid: (json['bid'] as num).toDouble(),
      ask: (json['ask'] as num).toDouble(),
      spreadPoints: (json['spreadPoints'] as num).toDouble(),
      timestamp: json['timestamp'] as int,
    );
  }

  final String symbol;
  final double bid;
  final double ask;
  final double spreadPoints;
  final int timestamp;
}
