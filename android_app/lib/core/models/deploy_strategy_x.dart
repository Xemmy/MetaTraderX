import 'execute_order.dart';

/// Deploys a Strategy X price-range grid (matches vps_bridge's
/// DEPLOY_STRATEGY_X schema, src/schemas/deployStrategyX.schema.ts). The EA
/// splits [rangeStart, rangeEnd] into `gridLevels` evenly spaced legs, all
/// on the side given by `direction`, and attaches `outerSL` to every leg as
/// a hard disaster-backup stop -- same "no SL, no order" rule as
/// EXECUTE_ORDER. `direction` is required (not inferred): every leg shares
/// the one `outerSL`, and a stop can only ever be valid on one side of an
/// entry (below for a BUY, above for a SELL), so `outerSL` must clear the
/// entire range on the side implied by `direction` -- see
/// order_validation.dart's validateGridOuterStopLoss. `totalRiskPercent` is
/// also checked against the bridge's own account-risk ceiling before it
/// ever reaches the EA, independent of the app-side validation here.
class DeployStrategyXPayload {
  const DeployStrategyXPayload({
    required this.deployId,
    required this.symbol,
    required this.direction,
    required this.rangeStart,
    required this.rangeEnd,
    required this.gridLevels,
    required this.outerSL,
    required this.totalRiskPercent,
  });

  final String deployId;
  final String symbol;
  final OrderSide direction;
  final double rangeStart;
  final double rangeEnd;
  final int gridLevels;
  final double outerSL;
  final double totalRiskPercent;

  Map<String, Object?> toJson() => {
        'deployId': deployId,
        'symbol': symbol,
        'direction': direction.wireValue,
        'rangeStart': rangeStart,
        'rangeEnd': rangeEnd,
        'gridLevels': gridLevels,
        'outerSL': outerSL,
        'totalRiskPercent': totalRiskPercent,
      };
}
