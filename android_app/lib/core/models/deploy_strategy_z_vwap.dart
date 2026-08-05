/// Deploys Strategy Z VWAP: a XAUUSD-oriented (but symbol-agnostic) scalp
/// that fades extreme moves away from the day's VWAP back toward it
/// (matches vps_bridge's DEPLOY_STRATEGY_Z_VWAP schema,
/// src/schemas/deployStrategyZVwap.schema.ts). Unlike
/// [DeployStrategyXPayload] this doesn't describe a fixed set of legs -- it
/// arms a standing per-symbol watcher on the EA (mt5_ea/StrategyZ_VWAP.mqh)
/// that keeps evaluating the entry signal on every closed candle until the
/// EA is restarted. `atrMultiplier`/`timeExitCandles` are both optional; the
/// EA falls back to its own defaults when omitted. `totalRiskPercent` is
/// also checked against the bridge's own account-risk ceiling and its
/// High-Frequency Risk Guard (three consecutive losses today blocks further
/// deploys until midnight server time) before it ever reaches the EA.
class DeployStrategyZVwapPayload {
  const DeployStrategyZVwapPayload({
    required this.deployId,
    required this.symbol,
    required this.totalRiskPercent,
    this.atrMultiplier,
    this.timeExitCandles,
    this.trailingStop = false,
  });

  final String deployId;
  final String symbol;
  final double totalRiskPercent;

  /// VWAP +/- ATR(14) * this defines the fade band.
  final double? atrMultiplier;

  /// Force-closes at market if still open after this many closed candles with no TP fill.
  final int? timeExitCandles;

  /// Opt-in Chandelier ATR trailing stop for this deploy's positions -- same
  /// deployId-keyed registry the grid uses, so every strategy trails through
  /// one implementation in the EA.
  final bool trailingStop;

  Map<String, Object?> toJson() => {
        'deployId': deployId,
        'symbol': symbol,
        'totalRiskPercent': totalRiskPercent,
        if (atrMultiplier != null) 'atrMultiplier': atrMultiplier,
        if (timeExitCandles != null) 'timeExitCandles': timeExitCandles,
        if (trailingStop) 'trailingStop': true,
      };
}
