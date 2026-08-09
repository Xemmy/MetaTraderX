/// Deploys Strategy Trend: a Donchian-channel breakout runner with
/// ATR-derived stops, volatility-targeted sizing and no take-profit
/// (matches vps_bridge's DEPLOY_STRATEGY_TREND schema,
/// src/schemas/deployStrategyTrend.schema.ts). Like
/// [DeployStrategyZVwapPayload] this doesn't describe a fixed set of legs --
/// it arms a standing per-symbol watcher on the EA
/// (mt5_ea/StrategyTrend.mqh) that keeps evaluating the entry signal on
/// every closed candle until the EA is restarted.
///
/// This is the ecosystem's only long-volatility strategy. Strategy X Grid,
/// Strategy Z VWAP, Strategy Envelopes and the Profit Cycle ladder are all
/// mean-reversion bets that price comes back, and all of them are gated OFF
/// by a TRENDING market regime. This one is gated off by a RANGING one
/// (vps_bridge's `risk/trendRiskGuard.ts`), so it covers the regime in which
/// the rest of the toolkit stands down.
///
/// There is deliberately no take-profit field. A trend follower's edge lives
/// entirely in a small number of large winners, so a fixed target truncates
/// the right tail while leaving the left tail intact -- see
/// mt5_ea/StrategyTrend.mqh's "NO TAKE-PROFIT, DELIBERATELY" section. Exits
/// are the opposite Donchian channel, the opt-in Chandelier trail, and the
/// ATR stop every unit always carries.
///
/// Every field after [totalRiskPercent] is optional; the EA falls back to
/// its own InpTrend* input for each one omitted. [totalRiskPercent] is
/// checked against the bridge's account-risk ceiling before it reaches the
/// EA, same as every other deploy.
class DeployStrategyTrendPayload {
  const DeployStrategyTrendPayload({
    required this.deployId,
    required this.symbol,
    required this.totalRiskPercent,
    this.entryPeriod,
    this.exitPeriod,
    this.atrStopMultiple,
    this.breakoutBufferAtr,
    this.maxUnits,
    this.minAdx,
    this.trailingStop = false,
  });

  final String deployId;
  final String symbol;

  /// TOTAL risk across every pyramid unit, not per-unit: the EA divides this
  /// by [maxUnits] to size each one, so raising the unit count never raises
  /// total exposure.
  final double totalRiskPercent;

  /// Donchian lookback for the entry channel. 20 is the classic length.
  final int? entryPeriod;

  /// Donchian lookback for the opposite-side exit channel. Shorter than
  /// [entryPeriod] or the EA clamps it to half of it -- an exit channel at
  /// least as long as the entry channel can't fire before the hard stop.
  final int? exitPeriod;

  /// Hard stop distance in ATRs. 2.0 is the classic "2N" unit.
  final double? atrStopMultiple;

  /// Extra distance beyond the channel edge, in ATRs, that the candle close
  /// must clear before the breakout counts -- the bare N-bar extreme is one
  /// of the most stop-hunted prices on the chart. 0 is the textbook rule.
  final double? breakoutBufferAtr;

  /// Pyramid unit cap; 1 means a single unit and no adds. Bounded at 8 by
  /// the schema to match the EA's ticket array.
  final int? maxUnits;

  /// ADX floor the deploy's own symbol/timeframe must clear for a breakout
  /// to be taken -- the inverse of the grid's "only when ADX is low" gate.
  final double? minAdx;

  /// Opt-in Chandelier ATR trailing stop for this deploy's positions -- same
  /// deployId-keyed registry the grid uses, so every strategy trails through
  /// one implementation in the EA. Matters more here than anywhere else:
  /// with no take-profit, the trail is what realizes a large open profit
  /// without capping the run that produced it.
  final bool trailingStop;

  Map<String, Object?> toJson() => {
        'deployId': deployId,
        'symbol': symbol,
        'totalRiskPercent': totalRiskPercent,
        if (entryPeriod != null) 'entryPeriod': entryPeriod,
        if (exitPeriod != null) 'exitPeriod': exitPeriod,
        if (atrStopMultiple != null) 'atrStopMultiple': atrStopMultiple,
        if (breakoutBufferAtr != null) 'breakoutBufferAtr': breakoutBufferAtr,
        if (maxUnits != null) 'maxUnits': maxUnits,
        if (minAdx != null) 'minAdx': minAdx,
        if (trailingStop) 'trailingStop': true,
      };
}
