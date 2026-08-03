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
    this.tp1,
    this.tp2,
    this.tp3,
    this.overrideGuard,
  });

  final String deployId;
  final String symbol;
  final OrderSide direction;
  final double rangeStart;
  final double rangeEnd;
  final int gridLevels;
  final double outerSL;
  final double totalRiskPercent;

  /// Optional three-level exit ladder -- each independent, see
  /// grid_calculator.dart's gridBucketForLevel/validateGridTpLevel for how
  /// a price applies to its bucket of levels. Omitted buckets keep running
  /// with no fixed take-profit, same as before this field existed.
  final double? tp1;
  final double? tp2;
  final double? tp3;

  /// "Trade Anyway": names one guard the trader has deliberately chosen to
  /// override for this deploy (e.g. `MARKET_REGIME_TRENDING`). Scoped by
  /// name on purpose -- the bridge honours it only for the guard actually
  /// named, and only if that guard is on its own allow-list
  /// (risk/overridableGuards.ts), so every other guard still applies.
  /// Null on a normal deploy.
  final String? overrideGuard;

  DeployStrategyXPayload withOverrideGuard(String code) => DeployStrategyXPayload(
        deployId: deployId,
        symbol: symbol,
        direction: direction,
        rangeStart: rangeStart,
        rangeEnd: rangeEnd,
        gridLevels: gridLevels,
        outerSL: outerSL,
        totalRiskPercent: totalRiskPercent,
        tp1: tp1,
        tp2: tp2,
        tp3: tp3,
        overrideGuard: code,
      );

  Map<String, Object?> toJson() => {
        'deployId': deployId,
        'symbol': symbol,
        'direction': direction.wireValue,
        'rangeStart': rangeStart,
        'rangeEnd': rangeEnd,
        'gridLevels': gridLevels,
        'outerSL': outerSL,
        'totalRiskPercent': totalRiskPercent,
        if (tp1 != null) 'tp1': tp1,
        if (tp2 != null) 'tp2': tp2,
        if (tp3 != null) 'tp3': tp3,
        if (overrideGuard != null) 'overrideGuard': overrideGuard,
      };
}
