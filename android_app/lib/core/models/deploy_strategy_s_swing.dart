/// Deploys Strategy S Swing: D1 EMA trend filter with H4 pullback entries,
/// one position at a time, held for days (matches vps_bridge's
/// DEPLOY_STRATEGY_S_SWING schema, src/schemas/deployStrategySSwing.schema.ts;
/// EA side mt5_ea/StrategyS_Swing.mqh). Persisted on the EA across restarts
/// until STOP_STRATEGY_DEPLOY. Optional fields are omitted from the wire
/// when null so the EA uses its own InpSw* defaults.
class DeployStrategySSwingPayload {
  const DeployStrategySSwingPayload({
    required this.deployId,
    required this.symbol,
    required this.totalRiskPercent,
    this.rewardRiskRatio,
    this.atrSlMultiplier,
    this.adxMin,
    this.maxHoldDays,
    this.trailingStop = false,
  });

  final String deployId;
  final String symbol;

  /// Per-trade risk, % of balance; the schema caps it at 5.
  final double totalRiskPercent;

  /// TP distance = SL distance * this.
  final double? rewardRiskRatio;

  /// SL distance floor = H4 ATR(14) * this.
  final double? atrSlMultiplier;

  /// Entries only while D1 ADX(14) >= this.
  final double? adxMin;

  /// Time exit after this many days open.
  final int? maxHoldDays;

  /// Opt-in Chandelier ATR trailing stop, same as Strategy Z's.
  final bool trailingStop;

  Map<String, Object?> toJson() => {
        'deployId': deployId,
        'symbol': symbol,
        'totalRiskPercent': totalRiskPercent,
        if (rewardRiskRatio != null) 'rewardRiskRatio': rewardRiskRatio,
        if (atrSlMultiplier != null) 'atrSlMultiplier': atrSlMultiplier,
        if (adxMin != null) 'adxMin': adxMin,
        if (maxHoldDays != null) 'maxHoldDays': maxHoldDays,
        if (trailingStop) 'trailingStop': true,
      };
}
