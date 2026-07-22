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
  });

  factory TradeUpdatePayload.fromJson(Map<String, dynamic> json) {
    return TradeUpdatePayload(
      orderId: json['orderId'] as String,
      ticket: json['ticket'] as int,
      status: TradeStatus.fromWireValue(json['status'] as String),
      timestamp: json['timestamp'] as int,
      price: (json['price'] as num?)?.toDouble(),
      volume: (json['volume'] as num?)?.toDouble(),
    );
  }

  final String orderId;
  final int ticket;
  final TradeStatus status;
  final int timestamp;
  final double? price;
  final double? volume;
}
