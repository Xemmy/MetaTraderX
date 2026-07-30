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
    this.tMobileSentMs,
    this.tVpsReceivedMs,
    this.tEaReceivedMs,
    this.tBrokerFilledMs,
    this.executionLatencyMs,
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
      tMobileSentMs: (json['tMobileSentMs'] as num?)?.toInt(),
      tVpsReceivedMs: (json['tVpsReceivedMs'] as num?)?.toInt(),
      tEaReceivedMs: (json['tEaReceivedMs'] as num?)?.toInt(),
      tBrokerFilledMs: (json['tBrokerFilledMs'] as num?)?.toInt(),
      executionLatencyMs: (json['executionLatencyMs'] as num?)?.toInt(),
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

  /// Phase 7 end-to-end execution trace (Touch Event -> VPS -> EA -> Broker
  /// Fill), all epoch-ms. Present only on a traceable EXECUTE_ORDER entry
  /// fill; null for rejections, closes, and broker/server-triggered events,
  /// same as [latencyMs]. See core/analytics/execution_latency.dart.
  final int? tMobileSentMs;
  final int? tVpsReceivedMs;

  /// Second-resolution only (the EA has no reliable sub-second wall clock)
  /// -- useful for a rough timeline, not for computing deltas against
  /// [tMobileSentMs]/[tVpsReceivedMs]. See [executionLatencyMs].
  final int? tEaReceivedMs;
  final int? tBrokerFilledMs;

  /// The full pipeline latency behind the "Executed in Nms" badge, computed
  /// EA-side as (tVpsReceivedMs - tMobileSentMs) + latencyMs -- deliberately
  /// not tBrokerFilledMs - tMobileSentMs, which would difference a
  /// millisecond-accurate stamp against a second-resolution one.
  final int? executionLatencyMs;
}
