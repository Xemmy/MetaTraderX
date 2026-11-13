/// One journaled fill or close, as the bridge's trade journal records it
/// (vps_bridge `TradeHistoryEntryPayload`).
class TradeHistoryEntry {
  const TradeHistoryEntry({
    required this.ticket,
    required this.orderId,
    required this.symbol,
    required this.status,
    required this.timestamp,
    this.price,
    this.volume,
    this.profit,
    this.commission,
    this.swap,
    this.netRealizedPnl,
    this.tranche,
  });

  factory TradeHistoryEntry.fromJson(Map<String, dynamic> json) {
    double? num_(String key) => (json[key] as num?)?.toDouble();
    return TradeHistoryEntry(
      ticket: (json['ticket'] as num?)?.toInt() ?? 0,
      orderId: json['orderId'] as String? ?? '',
      symbol: json['symbol'] as String? ?? 'UNKNOWN',
      status: json['status'] as String? ?? '',
      timestamp: DateTime.fromMillisecondsSinceEpoch((json['timestamp'] as num?)?.toInt() ?? 0, isUtc: true),
      price: num_('price'),
      volume: num_('volume'),
      profit: num_('profit'),
      commission: num_('commission'),
      swap: num_('swap'),
      netRealizedPnl: num_('netRealizedPnl'),
      tranche: json['tranche'] as String?,
    );
  }

  final int ticket;
  final String orderId;
  final String symbol;

  /// `FILLED` or `CLOSED`.
  final String status;
  final DateTime timestamp;
  final double? price;
  final double? volume;
  final double? profit;
  final double? commission;
  final double? swap;

  /// profit + commission + swap, present on a CLOSED entry only.
  final double? netRealizedPnl;
  final String? tranche;

  bool get isClosed => status == 'CLOSED' && netRealizedPnl != null;
}

/// The bridge's TRADE_HISTORY reply: newest entry first.
class TradeHistory {
  const TradeHistory({required this.accountId, required this.entries});

  factory TradeHistory.fromJson(Map<String, dynamic> json) {
    final raw = json['entries'];
    final entries = raw is List
        ? raw.whereType<Map<String, dynamic>>().map(TradeHistoryEntry.fromJson).toList()
        : <TradeHistoryEntry>[];
    return TradeHistory(accountId: json['accountId'] as String? ?? '', entries: entries);
  }

  static const TradeHistory empty = TradeHistory(accountId: '', entries: []);

  final String accountId;
  final List<TradeHistoryEntry> entries;
}
