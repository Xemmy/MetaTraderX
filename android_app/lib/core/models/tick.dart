/// Mirrors the EA's TICK broadcast (mt5_ea/README.md): pushed from
/// `OnTick()` for the EA's own attached chart symbol whenever its bid/ask
/// actually changes, and (Multi-Symbol Price Streaming) from `OnTimer()`'s
/// watch-list poll for any extra symbol this app asked the EA to watch via
/// SUBSCRIBE_SYMBOLS -- see [AccountSnapshot.ticksBySymbol]. Not one of
/// vps_bridge's schema-validated message types -- the bridge forwards
/// whatever `type` the EA sends, so this rides the same channel without
/// needing a bridge-side schema change.
///
/// Still only ever arrives for a symbol the EA is actually watching -- the
/// chart's own, or one named in a SUBSCRIBE_SYMBOLS this app sent -- never
/// an arbitrary typed symbol with nothing behind it.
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
