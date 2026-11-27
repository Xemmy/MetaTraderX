/// Payload for DEPLOY_TRADE_ZONE (vps_bridge's deployTradeZone.schema.ts).
///
/// A Zone is a Buy or Sell price band on one symbol. The EA places an
/// equal-risk ladder of broker LIMIT orders inside it at once, every leg
/// sharing [stopLoss] and [takeProfit]. Both prices are required: an order
/// without a stop loss is never sent. Optional fields are left off the wire
/// when null (the EA reads a JSON null as 0).
class DeployTradeZonePayload {
  const DeployTradeZonePayload({
    required this.zoneId,
    required this.symbol,
    required this.isBuy,
    required this.lowerPrice,
    required this.upperPrice,
    required this.stopLoss,
    required this.takeProfit,
    required this.totalRiskPercent,
    this.tranches,
    this.reentries,
    this.alert = false,
    this.approachPips,
    this.expiresAt,
    this.startPaused = false,
  });

  /// Must match the schema's `^tz-[A-Za-z0-9_-]{1,61}$`.
  final String zoneId;
  final String symbol;
  final bool isBuy;
  final double lowerPrice;
  final double upperPrice;
  final double stopLoss;
  final double takeProfit;

  /// % of balance lost if one whole ladder hits the stop (schema max 20).
  final double totalRiskPercent;

  /// 1..5; null = the EA's default (3).
  final int? tranches;

  /// 0..5 reentries after a take-profit exit; null = 0.
  final int? reentries;
  final bool alert;
  final double? approachPips;

  /// Epoch ms.
  final int? expiresAt;
  final bool startPaused;

  Map<String, Object?> toJson() => {
        'zoneId': zoneId,
        'symbol': symbol,
        'direction': isBuy ? 'BUY_ZONE' : 'SELL_ZONE',
        'lowerPrice': lowerPrice,
        'upperPrice': upperPrice,
        'stopLoss': stopLoss,
        'takeProfit': takeProfit,
        'totalRiskPercent': totalRiskPercent,
        if (tranches != null) 'tranches': tranches,
        if (reentries != null && reentries! > 0) 'reentries': reentries,
        if (alert) 'alert': true,
        if (approachPips != null) 'approachPips': approachPips,
        if (expiresAt != null) 'expiresAt': expiresAt,
        if (startPaused) 'startPaused': true,
      };
}

/// Payload for PAUSE_TRADE_ZONE / RESUME_TRADE_ZONE / REMOVE_TRADE_ZONE.
class TradeZoneCommandPayload {
  const TradeZoneCommandPayload({required this.zoneId, this.closePositions = false});

  final String zoneId;

  /// REMOVE only. Sent only when true: removing a zone never closes a
  /// position the trader did not ask to close.
  final bool closePositions;

  Map<String, Object?> toJson() => {
        'zoneId': zoneId,
        if (closePositions) 'closePositions': true,
      };
}
