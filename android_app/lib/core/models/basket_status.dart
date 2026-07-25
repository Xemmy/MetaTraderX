/// One open position in the EA's basket, as reported by BASKET_STATUS.
class BasketPosition {
  const BasketPosition({
    required this.ticket,
    required this.orderId,
    required this.tranche,
    required this.symbol,
    required this.floatingPnl,
    required this.swap,
    required this.commission,
    this.sl,
    this.tp,
  });

  factory BasketPosition.fromJson(Map<String, dynamic> json) {
    final sl = (json['sl'] as num?)?.toDouble();
    final tp = (json['tp'] as num?)?.toDouble();
    return BasketPosition(
      ticket: json['ticket'] as int,
      orderId: json['orderId'] as String,
      tranche: json['tranche'] as String,
      symbol: json['symbol'] as String,
      floatingPnl: (json['floatingPnl'] as num).toDouble(),
      swap: (json['swap'] as num).toDouble(),
      commission: (json['commission'] as num).toDouble(),
      sl: (sl == null || sl == 0) ? null : sl,
      tp: (tp == null || tp == 0) ? null : tp,
    );
  }

  final int ticket;
  final String orderId;

  /// "A-Scalp" | "B-Structure" | "C-Runner" | "Grid-L`n`" (grid level `n`).
  final String tranche;
  final String symbol;
  final double floatingPnl;
  final double swap;
  final double commission;

  /// Current stop loss / take profit, as last reported by BASKET_STATUS.
  /// Null when unset (MT5 reports an unset stop as price 0).
  final double? sl;
  final double? tp;

  bool get isRunner => tranche == 'C-Runner';
}

/// Mirrors the EA's periodic BASKET_STATUS broadcast (mt5_ea/README.md):
/// sent every few seconds while at least one of the EA's positions is open,
/// never when the basket is flat.
class BasketStatusPayload {
  const BasketStatusPayload({
    required this.totalFloatingPnl,
    required this.breakevenEnabled,
    required this.breakevenLocked,
    required this.positions,
    required this.timestamp,
  });

  factory BasketStatusPayload.fromJson(Map<String, dynamic> json) {
    final positionsJson = json['positions'];
    return BasketStatusPayload(
      totalFloatingPnl: (json['totalFloatingPnl'] as num).toDouble(),
      breakevenEnabled: json['breakevenEnabled'] as bool,
      breakevenLocked: json['breakevenLocked'] as bool,
      positions: positionsJson is List
          ? positionsJson.map((p) => BasketPosition.fromJson((p as Map).cast<String, dynamic>())).toList()
          : const [],
      timestamp: json['timestamp'] as int,
    );
  }

  final double totalFloatingPnl;
  final bool breakevenEnabled;
  final bool breakevenLocked;
  final List<BasketPosition> positions;
  final int timestamp;
}
