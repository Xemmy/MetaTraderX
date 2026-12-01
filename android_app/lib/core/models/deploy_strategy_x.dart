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
    this.gridTpPercent,
    this.gridTrailArmPercent,
    this.gridTrailGiveBackPercent,
    this.gridCycles,
    this.autoRecenter,
    this.overrideGuard,
    this.trailingStop = false,
    this.lotWeights,
    this.lotPerLevel,
    this.tpParts,
    this.riskTier,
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

  /// Scalp Grid: close every leg of *this* grid once its own combined
  /// floating P&L reaches this percent of account balance. Scoped to one
  /// grid, unlike the account-wide basket target, which measures every
  /// position the EA owns. A percent rather than a money amount because the
  /// EA re-resolves it against the live balance at the start of each cycle --
  /// see grid_calculator.dart's estimateGridCycleTargetMoney for the `$`
  /// preview, which is advisory only. Null disables the target.
  final double? gridTpPercent;

  /// Scalp Grid give-back lock, part 1: peak floating profit (percent of
  /// balance) this grid must reach before the lock arms. Independent of
  /// [gridTpPercent] -- set both to bank at the target but still protect a
  /// cycle that stalls short of it. Null disables the lock.
  final double? gridTrailArmPercent;

  /// Scalp Grid give-back lock, part 2: once armed, close the grid when it
  /// has given back this percent of its own peak floating profit. A percent
  /// of peak rather than a fixed money give-back so the allowance scales with
  /// how good the cycle got. Only meaningful alongside [gridTrailArmPercent].
  final double? gridTrailGiveBackPercent;

  /// Scalp Grid auto-recycle: total cycles this deploy may run, including the
  /// first. 1 (or null) is the one-shot behaviour -- the grid runs once and is
  /// done. A cycle only ever recycles after the grid closed on its own target
  /// or give-back lock; stop-outs, a manual CLOSE_ALL/NUKE_ALL, and the EA's
  /// equity kill-switch all empty the grid without triggering a redeploy.
  final int? gridCycles;

  /// Scalp Grid: have the EA slide the whole ladder onto the live tick at the
  /// instant it deploys (and again at each recycle), preserving the range
  /// width and outer-SL offset exactly as sent. Only the ladder's *position*
  /// is re-derived, never its shape -- so whatever was hand-tuned here
  /// survives, and the bridge's margin estimate stays honest.
  final bool? autoRecenter;

  /// "Trade Anyway": names one guard the trader has deliberately chosen to
  /// override for this deploy (e.g. `MARKET_REGIME_TRENDING`). Scoped by
  /// name on purpose -- the bridge honours it only for the guard actually
  /// named, and only if that guard is on its own allow-list
  /// (risk/overridableGuards.ts), so every other guard still applies.
  /// Null on a normal deploy.
  final String? overrideGuard;

  /// Opt-in Chandelier ATR trailing stop for this deploy's positions (see
  /// mt5_ea's UpdateChandelierTrail). Armed for the deploy as a whole, so
  /// whichever legs actually fill -- one, two, or the full ladder -- start
  /// trailing as soon as they exist, with no wait for the rest. The ATR
  /// period/multiplier/timeframe are EA inputs, not per-deploy fields.
  final bool trailingStop;

  /// Lot split across the ladder: one relative weight per level, NEAREST
  /// MARKET FIRST (the top of a BUY grid's range, the bottom of a SELL
  /// grid's). `[1, 1]` is 50/50, `[1, 1, 1]` is 33/33/33, `[50, 30, 20]`
  /// front-loads the level nearest price. See core/models/grid_lot_split.dart
  /// for the presets that build these.
  ///
  /// Shapes where the risk goes, never how much: the EA scales the weights
  /// so the whole ladder stopping out at [outerSL] still costs exactly
  /// [totalRiskPercent]. Null keeps the historical equal-RISK split, which
  /// is also what an EA older than 3.20 does with any value here.
  final List<double>? lotWeights;

  /// Fixed lot for every leg ("0.05 per order"). [gridLevels] is then the
  /// most legs of this lot that fit [totalRiskPercent] at [outerSL]
  /// (fixed_lot_grid_calculator.dart), and [totalRiskPercent] becomes the
  /// ceiling the EA re-checks: it places every leg or refuses the grid,
  /// never trims it. Not combinable with [lotWeights]. Null keeps the
  /// risk-sized legs.
  final double? lotPerLevel;

  /// 3 (null) = TP1/TP2/TP3 thirds; 4 = quarters, the last one a runner with
  /// no TP ("TP4 open"). Buckets go by level index from the range's low edge
  /// (gridBucketForLevel), so the runner is the highest-priced quarter.
  final int? tpParts;

  /// Half (50%) or Full (100%) of balance at the stop, for a fixed-lot grid
  /// only; [totalRiskPercent] must then be exactly 50 or 100. A Full grid
  /// pauses the EA's equity kill-switch while any of its legs is live. Null
  /// on an ordinary grid (at most 20%).
  final GridRiskTier? riskTier;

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
        gridTpPercent: gridTpPercent,
        gridTrailArmPercent: gridTrailArmPercent,
        gridTrailGiveBackPercent: gridTrailGiveBackPercent,
        gridCycles: gridCycles,
        autoRecenter: autoRecenter,
        trailingStop: trailingStop,
        lotWeights: lotWeights,
        lotPerLevel: lotPerLevel,
        tpParts: tpParts,
        riskTier: riskTier,
        overrideGuard: code,
      );

  /// The same deploy for one copy-trade leg: its own [deployId] (so a reply
  /// names exactly one account's leg) and that account's Risk %. Everything
  /// else -- ladder, stops, split, cycle settings -- is copied as-is.
  DeployStrategyXPayload forCopyLeg({required String deployId, required double totalRiskPercent}) =>
      DeployStrategyXPayload(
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
        gridTpPercent: gridTpPercent,
        gridTrailArmPercent: gridTrailArmPercent,
        gridTrailGiveBackPercent: gridTrailGiveBackPercent,
        gridCycles: gridCycles,
        autoRecenter: autoRecenter,
        trailingStop: trailingStop,
        lotWeights: lotWeights,
        lotPerLevel: lotPerLevel,
        tpParts: tpParts,
        riskTier: riskTier,
        overrideGuard: overrideGuard,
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
        if (gridTpPercent != null) 'gridTpPercent': gridTpPercent,
        if (gridTrailArmPercent != null) 'gridTrailArmPercent': gridTrailArmPercent,
        if (gridTrailGiveBackPercent != null) 'gridTrailGiveBackPercent': gridTrailGiveBackPercent,
        if (gridCycles != null) 'gridCycles': gridCycles,
        if (autoRecenter != null) 'autoRecenter': autoRecenter,
        if (trailingStop) 'trailingStop': true,
        if (overrideGuard != null) 'overrideGuard': overrideGuard,
        if (lotWeights != null) 'lotWeights': lotWeights,
        if (lotPerLevel != null) 'lotPerLevel': lotPerLevel,
        if (tpParts != null) 'tpParts': tpParts,
        if (riskTier != null) 'riskTier': riskTier!.wireValue,
      };
}

/// DEPLOY_STRATEGY_X.riskTier: the two whole-balance shares a fixed-lot grid
/// may be sized to, the same two a Max Lot ladder offers.
enum GridRiskTier {
  half('HALF', 50),
  full('FULL', 100);

  const GridRiskTier(this.wireValue, this.percent);

  final String wireValue;

  /// The exact totalRiskPercent this tier must be sent with.
  final double percent;
}
