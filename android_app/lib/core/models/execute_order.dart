enum OrderSide {
  buy('BUY'),
  sell('SELL');

  const OrderSide(this.wireValue);

  final String wireValue;
}

/// Mirrors vps_bridge's EXECUTE_ORDER JSON schema
/// (src/schemas/executeOrder.schema.ts). `stopLoss` is required: the bridge
/// and the EA both reject SL-less orders, but we validate client-side too so
/// the trader gets immediate feedback instead of a round-trip rejection.
class ExecuteOrderPayload {
  const ExecuteOrderPayload({
    required this.orderId,
    required this.symbol,
    required this.side,
    required this.volume,
    required this.stopLoss,
    this.takeProfit,
    this.comment,
    this.price,
    this.reanchorStops = false,
    this.overrideGuard,
  });

  final String orderId;
  final String symbol;
  final OrderSide side;
  final double volume;
  final double stopLoss;
  final double? takeProfit;
  final String? comment;

  /// The price we observed (the live ask for a BUY, bid for a SELL) at
  /// submit time. Purely advisory: the bridge's max-slippage guard
  /// (vps_bridge/src/risk/slippageGuard.ts, CLAUDE.md Phase 6) uses it to
  /// reject an order that's since drifted too far from the broker's live
  /// tick. Omitting it just skips that guard -- the EA always executes at
  /// the current market price regardless.
  final double? price;

  /// Copy-trade leg to an account on a DIFFERENT broker: the EA (3.30+)
  /// shifts [stopLoss]/[takeProfit] by (its own entry - [price]) so the stop
  /// distance survives a feed offset between brokers. Needs [price]; the EA
  /// refuses the order rather than send an un-shifted stop without it.
  final bool reanchorStops;

  /// "Trade Anyway": the one guard the trader chose to waive for this order
  /// (only `SLIPPAGE_EXCEEDED` is honoured by the bridge). Bridge-only.
  final String? overrideGuard;

  /// A copy of this order for a retry: new [orderId] and a fresh [price],
  /// with [guard] named as the one being waived.
  ExecuteOrderPayload retryWithOverride({required String orderId, required double? price, required String guard}) =>
      ExecuteOrderPayload(
        orderId: orderId,
        symbol: symbol,
        side: side,
        volume: volume,
        stopLoss: stopLoss,
        takeProfit: takeProfit,
        comment: comment,
        price: price,
        reanchorStops: reanchorStops,
        overrideGuard: guard,
      );

  Map<String, Object?> toJson() => {
        'orderId': orderId,
        'symbol': symbol,
        'side': side.wireValue,
        'volume': volume,
        'stopLoss': stopLoss,
        if (takeProfit != null) 'takeProfit': takeProfit,
        if (comment != null) 'comment': comment,
        if (price != null) 'price': price,
        if (reanchorStops) 'reanchorStops': true,
        if (overrideGuard != null) 'overrideGuard': overrideGuard,
      };
}
