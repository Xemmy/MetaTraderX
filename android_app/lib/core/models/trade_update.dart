enum TradeStatus {
  filled('FILLED'),
  partial('PARTIAL'),
  rejected('REJECTED'),
  closed('CLOSED'),
  modified('MODIFIED'),

  /// Distance-Aware Grid Deployment Guard: a Strategy X grid the EA has
  /// registered but deliberately not placed any legs for, because the market
  /// was Trending and the requested range was still clear of price. It stays
  /// parked until price reaches the range *and* ADX has dropped back below
  /// threshold -- or until the trader overrides it with
  /// ACTIVATE_DORMANT_GRID. See StrategyXGrid.mqh's DormantGridUpdate.
  dormant('DORMANT');

  const TradeStatus(this.wireValue);

  final String wireValue;

  /// Null for a status this build doesn't know, rather than throwing.
  ///
  /// This used to throw an ArgumentError, which was a live bug: the EA
  /// already sends DORMANT, and the throw happened inside the
  /// `messages.listen(_handleMessage)` callback in DashboardNotifier, which
  /// has no error handler -- so the update was dropped as an uncaught async
  /// error and the parked grid was invisible in the app. Returning null
  /// keeps a newer EA's unknown status a skipped message instead of a
  /// broken stream.
  static TradeStatus? fromWireValue(String? value) {
    for (final status in TradeStatus.values) {
      if (status.wireValue == value) return status;
    }
    return null;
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
    this.reason,
    this.retcode,
  });

  /// Throws [FormatException] on a status this build doesn't recognise --
  /// caught and logged by DashboardNotifier's message handler, so one
  /// message from a newer EA is skipped rather than taking down the stream.
  factory TradeUpdatePayload.fromJson(Map<String, dynamic> json) {
    final status = TradeStatus.fromWireValue(json['status'] as String?);
    if (status == null) {
      throw FormatException('Unknown trade status: ${json['status']}');
    }
    return TradeUpdatePayload(
      orderId: json['orderId'] as String,
      ticket: json['ticket'] as int,
      status: status,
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
      reason: json['reason'] as String?,
      retcode: (json['retcode'] as num?)?.toInt(),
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

  /// Why a REJECTED update was refused (EA validation text or broker
  /// comment). Null on every other status and from an EA older than this field.
  final String? reason;

  /// Broker trade-server return code behind a REJECTED order, when known.
  final int? retcode;
}
