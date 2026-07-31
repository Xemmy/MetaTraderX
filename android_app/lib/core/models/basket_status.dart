import 'execute_order.dart';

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
    this.direction,
    this.volume,
    this.openPrice,
    this.currentPrice,
  });

  factory BasketPosition.fromJson(Map<String, dynamic> json) {
    final sl = (json['sl'] as num?)?.toDouble();
    final tp = (json['tp'] as num?)?.toDouble();
    final direction = json['direction'];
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
      direction: direction == 'BUY'
          ? OrderSide.buy
          : direction == 'SELL'
              ? OrderSide.sell
              : null,
      volume: (json['volume'] as num?)?.toDouble(),
      // Absent when talking to an EA older than these BASKET_STATUS fields --
      // the compact trade card simply omits the entry/current price chips.
      openPrice: (json['openPrice'] as num?)?.toDouble(),
      currentPrice: (json['currentPrice'] as num?)?.toDouble(),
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

  /// Position side and lot size. Null when talking to an EA older than
  /// these BASKET_STATUS fields -- the Scale In button (which needs the
  /// side to mirror it) simply doesn't render in that case.
  final OrderSide? direction;
  final double? volume;

  /// Entry price and last-known current price, as last reported by
  /// BASKET_STATUS. Null when talking to an EA older than these fields.
  final double? openPrice;
  final double? currentPrice;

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
