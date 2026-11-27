/// Mirrors the EA's TRADE_ZONES_STATUS broadcast (mt5_ea/TradeZones.mqh's
/// SendTradeZonesStatus): every zone the EA holds. Current state, not an
/// event -- the bridge caches and replays it on connect, and an empty
/// [zones] list means "this EA supports Zones and has none". An EA that
/// predates Zones never sends one, which is how the app knows to say so.
/// Carries no ticket by design.
class TradeZonesStatus {
  const TradeZonesStatus({required this.zones, required this.timestamp});

  factory TradeZonesStatus.fromJson(Map<String, dynamic> json) {
    final raw = json['zones'];
    final zones = <TradeZoneStatus>[];
    if (raw is List) {
      for (final entry in raw) {
        if (entry is Map<String, dynamic>) {
          final parsed = TradeZoneStatus.tryParse(entry);
          if (parsed != null) zones.add(parsed);
        }
      }
    }
    return TradeZonesStatus(zones: zones, timestamp: (json['timestamp'] as num?)?.toInt() ?? 0);
  }

  final List<TradeZoneStatus> zones;

  /// The EA's clock (epoch ms) when it built the frame.
  final int timestamp;
}

/// One zone's state. Unknown `state` strings from a newer EA are kept
/// verbatim rather than mapped to a guess.
class TradeZoneStatus {
  const TradeZoneStatus({
    required this.zoneId,
    required this.symbol,
    required this.isBuy,
    required this.lowerPrice,
    required this.upperPrice,
    required this.state,
    required this.distancePips,
    required this.tranchesPlanned,
    required this.tranchesFilled,
    required this.openVolume,
    required this.stopLoss,
    required this.takeProfit,
    required this.totalRiskPercent,
    required this.floatingPnl,
    required this.alert,
    required this.reentries,
    required this.reentriesUsed,
    this.avgEntry,
    this.lastReason,
  });

  /// Null when the entry lacks a zoneId (it could not be paused or removed).
  /// Every other field is tolerant of an older EA that omits it.
  static TradeZoneStatus? tryParse(Map<String, dynamic> json) {
    final zoneId = json['zoneId'];
    if (zoneId is! String || zoneId.isEmpty) return null;
    double num0(String key) => (json[key] as num?)?.toDouble() ?? 0;
    final avg = json['avgEntry'];
    final reason = json['lastReason'];
    return TradeZoneStatus(
      zoneId: zoneId,
      symbol: json['symbol'] as String? ?? '',
      isBuy: json['direction'] != 'SELL_ZONE',
      lowerPrice: num0('lowerPrice'),
      upperPrice: num0('upperPrice'),
      state: json['state'] as String? ?? 'PENDING',
      distancePips: num0('distancePips'),
      tranchesPlanned: (json['tranchesPlanned'] as num?)?.toInt() ?? 0,
      tranchesFilled: (json['tranchesFilled'] as num?)?.toInt() ?? 0,
      openVolume: num0('openVolume'),
      avgEntry: avg is num && avg > 0 ? avg.toDouble() : null,
      stopLoss: num0('stopLoss'),
      takeProfit: num0('takeProfit'),
      totalRiskPercent: num0('totalRiskPercent'),
      floatingPnl: num0('floatingPnl'),
      alert: json['alert'] == true,
      reentries: (json['reentries'] as num?)?.toInt() ?? 0,
      reentriesUsed: (json['reentriesUsed'] as num?)?.toInt() ?? 0,
      lastReason: reason is String && reason.isNotEmpty ? reason : null,
    );
  }

  final String zoneId;

  /// The broker's spelling.
  final String symbol;
  final bool isBuy;
  final double lowerPrice;
  final double upperPrice;

  /// PENDING, APPROACHING, ACTIVE, PAUSED, REMOVING, EXPIRED, CANCELLED or DONE.
  final String state;

  /// Pips from the market to the near edge; 0 at or inside it.
  final double distancePips;
  final int tranchesPlanned;
  final int tranchesFilled;
  final double openVolume;

  /// Volume-weighted entry; null unless something is open.
  final double? avgEntry;
  final double stopLoss;
  final double takeProfit;
  final double totalRiskPercent;
  final double floatingPnl;
  final bool alert;
  final int reentries;
  final int reentriesUsed;
  final String? lastReason;

  bool get isPaused => state == 'PAUSED';

  /// Nothing more will happen on its own.
  bool get isFinished => state == 'DONE' || state == 'EXPIRED' || state == 'CANCELLED';

  /// Near price or holding a position: what the Dashboard strip is for.
  bool get isNearOrLive => state == 'APPROACHING' || state == 'ACTIVE';

  /// Trader-facing state, for the card's pill.
  String get stateLabel => switch (state) {
        'PENDING' => 'Waiting',
        'APPROACHING' => 'Close',
        'ACTIVE' => 'Filled',
        'PAUSED' => 'Paused',
        'REMOVING' => 'Removing',
        'DONE' => 'Done',
        'EXPIRED' => 'Expired',
        'CANCELLED' => 'Cancelled',
        _ => state,
      };
}
