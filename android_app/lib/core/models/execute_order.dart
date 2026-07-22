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
  });

  final String orderId;
  final String symbol;
  final OrderSide side;
  final double volume;
  final double stopLoss;
  final double? takeProfit;
  final String? comment;

  Map<String, Object?> toJson() => {
        'orderId': orderId,
        'symbol': symbol,
        'side': side.wireValue,
        'volume': volume,
        'stopLoss': stopLoss,
        if (takeProfit != null) 'takeProfit': takeProfit,
        if (comment != null) 'comment': comment,
      };
}
