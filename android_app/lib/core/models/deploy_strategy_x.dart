/// Deploys a Strategy X price-range grid (matches vps_bridge's
/// DEPLOY_STRATEGY_X schema, src/schemas/deployStrategyX.schema.ts). The EA
/// splits [rangeStart, rangeEnd] into `gridLevels` evenly spaced legs and
/// attaches `outerSL` to every leg as a hard disaster-backup stop -- same
/// "no SL, no order" rule as EXECUTE_ORDER. `totalRiskPercent` is checked
/// against the bridge's own account-risk ceiling before it ever reaches the
/// EA, independent of the app-side validation here.
class DeployStrategyXPayload {
  const DeployStrategyXPayload({
    required this.deployId,
    required this.symbol,
    required this.rangeStart,
    required this.rangeEnd,
    required this.gridLevels,
    required this.outerSL,
    required this.totalRiskPercent,
  });

  final String deployId;
  final String symbol;
  final double rangeStart;
  final double rangeEnd;
  final int gridLevels;
  final double outerSL;
  final double totalRiskPercent;

  Map<String, Object?> toJson() => {
        'deployId': deployId,
        'symbol': symbol,
        'rangeStart': rangeStart,
        'rangeEnd': rangeEnd,
        'gridLevels': gridLevels,
        'outerSL': outerSL,
        'totalRiskPercent': totalRiskPercent,
      };
}
