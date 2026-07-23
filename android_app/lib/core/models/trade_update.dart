enum TradeStatus {
  filled('FILLED'),
  partial('PARTIAL'),
  rejected('REJECTED'),
  closed('CLOSED'),
  modified('MODIFIED');

  const TradeStatus(this.wireValue);

  final String wireValue;

  static TradeStatus fromWireValue(String value) {
    return TradeStatus.values.firstWhere(
      (status) => status.wireValue == value,
      orElse: () => throw ArgumentError('Unknown trade status: $value'),
    );
  }
}

/// Mirrors vps_bridge's TRADE_UPDATE JSON schema
/// (src/schemas/tradeUpdate.schema.ts). Broadcast from the EA, via the
/// bridge, to every connected Android client.
class TradeUpdatePayload {
  const TradeUpdatePayload({
    required this.orderId,
    required this.ticket,
    required this.status,
    required this.timestamp,
    this.price,
    this.volume,
    this.tranche,
    this.profit,
    this.commission,
    this.swap,
    this.latencyMs,
  });

  factory TradeUpdatePayload.fromJson(Map<String, dynamic> json) {
    return TradeUpdatePayload(
      orderId: json['orderId'] as String,
      ticket: json['ticket'] as int,
      status: TradeStatus.fromWireValue(json['status'] as String),
      timestamp: json['timestamp'] as int,
      price: (json['price'] as num?)?.toDouble(),
      volume: (json['volume'] as num?)?.toDouble(),
      tranche: json['tranche'] as String?,
      profit: (json['profit'] as num?)?.toDouble(),
      commission: (json['commission'] as num?)?.toDouble(),
      swap: (json['swap'] as num?)?.toDouble(),
      latencyMs: (json['latencyMs'] as num?)?.toInt(),
    );
  }

  final String orderId;
  final int ticket;
  final TradeStatus status;
  final int timestamp;
  final double? price;
  final double? volume;

  /// "A-Scalp" | "B-Structure" | "C-Runner", null when not known (e.g. an
  /// early rejection before a tranche was ever assigned).
  final String? tranche;

  /// Realized P&L for this specific deal; 0 on entry fills.
  final double? profit;
  final double? commission;
  final double? swap;

  /// Ms from the EA's own order submit to this deal. Null for
  /// broker/server-triggered events (TP/SL hit, Chandelier trail) that have
  /// no corresponding EA-initiated submit to measure from.
  final int? latencyMs;
}
