/// START_PROFIT_CYCLE / STOP_PROFIT_CYCLE payloads.
///
/// Mirrors vps_bridge/src/schemas/startProfitCycle.schema.ts and
/// stopProfitCycle.schema.ts, which are the source of truth.
library;

class StartProfitCyclePayload {
  const StartProfitCyclePayload({
    required this.targetTicket,
    this.cycleId,
    this.symbol,
    this.reinvestmentRatio,
    this.atrGridMult,
    this.scalpVolume,
    this.maxScalpLossMoney,
    this.tpAtrMult,
  });

  /// The losing position to shave.
  final int targetTicket;
  final String? cycleId;
  final String? symbol;

  /// Fraction of each scalp's realized profit spent shaving.
  final double? reinvestmentRatio;
  final double? atrGridMult;
  final double? scalpVolume;

  /// 0 means no automatic abort. Omitting it takes the EA's own default.
  final double? maxScalpLossMoney;
  final int? tpAtrMult;

  Map<String, Object?> toJson() => {
        // A decimal STRING, matching the schema: MT5 tickets are 64-bit and
        // JSON has no integer type, so a large ticket silently loses
        // precision as a double -- and shaving the wrong position is not a
        // failure mode worth risking for tidiness.
        'targetTicket': targetTicket.toString(),
        if (cycleId != null) 'cycleId': cycleId,
        if (symbol != null) 'symbol': symbol,
        if (reinvestmentRatio != null) 'reinvestmentRatio': reinvestmentRatio,
        if (atrGridMult != null) 'atrGridMult': atrGridMult,
        if (scalpVolume != null) 'scalpVolume': scalpVolume,
        if (maxScalpLossMoney != null) 'maxScalpLossMoney': maxScalpLossMoney,
        if (tpAtrMult != null) 'tpAtrMult': tpAtrMult,
      };
}

class StopProfitCyclePayload {
  const StopProfitCyclePayload({required this.targetTicket});

  final int targetTicket;

  Map<String, Object?> toJson() => {'targetTicket': targetTicket.toString()};
}
