/// Deploys Strategy N Night Scalp: a mean-reversion scalp that only trades
/// the quiet late-US / Asian session (matches vps_bridge's
/// DEPLOY_STRATEGY_N_NIGHT_SCALP schema,
/// src/schemas/deployStrategyNNightScalp.schema.ts). Like
/// [DeployStrategyZVwapPayload] it arms a standing per-symbol watcher on the
/// EA (mt5_ea/StrategyN_NightScalp.mqh), but the EA persists it across
/// restarts -- it only ends on STOP_STRATEGY_DEPLOY ([StopStrategyDeployPayload]).
///
/// Every field but [deployId]/[symbol]/[totalRiskPercent] is optional and is
/// omitted from the wire when null, so the EA falls back to its own InpNs*
/// default for it.
class DeployStrategyNNightScalpPayload {
  const DeployStrategyNNightScalpPayload({
    required this.deployId,
    required this.symbol,
    required this.totalRiskPercent,
    this.timeframe,
    this.sessionStartHourGmt,
    this.sessionEndHourGmt,
    this.maxSpreadPips,
    this.takeProfitPips,
    this.stopLossAtrMult,
    this.maxTradesPerSession,
    this.adxMax,
    this.trailingStop = false,
  });

  /// Signal timeframes the schema accepts.
  static const List<String> timeframes = ['M1', 'M5', 'M15'];

  final String deployId;
  final String symbol;

  /// Per-trade risk, % of balance; the schema caps it at 5.
  final double totalRiskPercent;

  /// One of [timeframes].
  final String? timeframe;

  /// GMT session window, start inclusive / end exclusive; may wrap past midnight.
  final int? sessionStartHourGmt;
  final int? sessionEndHourGmt;

  /// No new entry above this spread.
  final double? maxSpreadPips;
  final double? takeProfitPips;

  /// Hard SL = ATR(14) on the signal timeframe * this.
  final double? stopLossAtrMult;
  final int? maxTradesPerSession;

  /// Entries only while ADX(14) is below this (ranging market).
  final double? adxMax;

  /// Opt-in Chandelier ATR trailing stop, same as Strategy Z's.
  final bool trailingStop;

  Map<String, Object?> toJson() => {
        'deployId': deployId,
        'symbol': symbol,
        'totalRiskPercent': totalRiskPercent,
        if (timeframe != null) 'timeframe': timeframe,
        if (sessionStartHourGmt != null) 'sessionStartHourGmt': sessionStartHourGmt,
        if (sessionEndHourGmt != null) 'sessionEndHourGmt': sessionEndHourGmt,
        if (maxSpreadPips != null) 'maxSpreadPips': maxSpreadPips,
        if (takeProfitPips != null) 'takeProfitPips': takeProfitPips,
        if (stopLossAtrMult != null) 'stopLossAtrMult': stopLossAtrMult,
        if (maxTradesPerSession != null) 'maxTradesPerSession': maxTradesPerSession,
        if (adxMax != null) 'adxMax': adxMax,
        if (trailingStop) 'trailingStop': true,
      };
}
