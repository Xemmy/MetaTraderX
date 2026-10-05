/// Which strategy the bridge's Smart Strategy Recommendation Engine
/// suggests deploying right now (vps_bridge/src/analysis/
/// strategyRecommender.ts). [none] is not a third strategy -- it means the
/// EA hasn't reported a usable reading for the requested symbol yet, so
/// there is deliberately no suggestion to show.
enum RecommendedStrategy {
  gridStrategyX('STRATEGY_X_GRID'),
  pullbackStrategyY('STRATEGY_Y_PULLBACK'),
  none('NONE');

  const RecommendedStrategy(this.wireValue);

  final String wireValue;

  static RecommendedStrategy fromWireValue(String? value) {
    for (final strategy in RecommendedStrategy.values) {
      if (strategy.wireValue == value) return strategy;
    }
    return RecommendedStrategy.none;
  }
}

/// The regime verdict accompanying a recommendation. Distinct from
/// [MarketRegime] (market_regime.dart), which mirrors the EA's own
/// broadcast and has no "unknown" case -- this one does, because a snapshot
/// request can legitimately be answered with "no data for that symbol yet".
enum RecommendedRegime {
  ranging('RANGING'),
  trending('TRENDING'),
  unknown('UNKNOWN');

  const RecommendedRegime(this.wireValue);

  final String wireValue;

  static RecommendedRegime fromWireValue(String? value) {
    for (final regime in RecommendedRegime.values) {
      if (regime.wireValue == value) return regime;
    }
    return RecommendedRegime.unknown;
  }
}

/// Drawdown headroom the bridge computed alongside the recommendation, so
/// the deployment screen can show the trader what's left of the hard
/// account limit before they size a deploy. Advisory: the real enforcement
/// is the EA's equity kill-switch plus the bridge's own deploy guards.
class RecommendationRiskBudget {
  const RecommendationRiskBudget({
    required this.maxAccountDrawdownPercent,
    required this.usedDrawdownPercent,
    required this.remainingDrawdownPercent,
    required this.suggestedMaxRiskPercent,
    required this.drawdownGuardDisabled,
    this.ceilingKnown = true,
  });

  factory RecommendationRiskBudget.fromJson(Map<String, dynamic> json) {
    final disabled = json['drawdownGuardDisabled'] as bool? ?? false;
    return RecommendationRiskBudget(
      // Never defaulted to a made-up ceiling: the wire always sends this
      // field, and substituting 20 here is exactly the "0 = ignore" landmine
      // strategyRecommender.ts's computeRiskBudget was fixed to stop
      // causing -- see docs/DRAWDOWN_AND_LOTCAP_PLAN.md.
      maxAccountDrawdownPercent: (json['maxAccountDrawdownPercent'] as num?)?.toDouble() ?? 0,
      usedDrawdownPercent: (json['usedDrawdownPercent'] as num?)?.toDouble(),
      remainingDrawdownPercent: (json['remainingDrawdownPercent'] as num?)?.toDouble(),
      suggestedMaxRiskPercent: (json['suggestedMaxRiskPercent'] as num?)?.toDouble() ?? 0,
      drawdownGuardDisabled: disabled,
      // Absent on a bridge older than 1.10.0, which only ever sent the number.
      ceilingKnown: json['ceilingKnown'] as bool? ?? true,
    );
  }

  /// The hard account ceiling the whole ecosystem is built around (80% by
  /// default; the bridge's MAX_ACCOUNT_DRAWDOWN_PERCENT sets it, and the EA
  /// clamps its own kill-switch into 0 or 1-99%). Read it, never hardcode
  /// it. Meaningless when [drawdownGuardDisabled] is true -- it's 0 in that
  /// case, not a real ceiling.
  final double maxAccountDrawdownPercent;

  /// How much of that ceiling is already spent. Null when the bridge had no
  /// balance cached to measure against, or when the guard is disabled.
  final double? usedDrawdownPercent;

  /// What's left of it. Null under the same conditions as
  /// [usedDrawdownPercent].
  final double? remainingDrawdownPercent;

  /// The total risk percent a new deploy should stay at or under.
  final double suggestedMaxRiskPercent;

  /// True when the trader has disabled the EA's equity kill-switch (a live
  /// ceiling of exactly 0). Screens must render an explicit "disabled"
  /// warning state here, never "0% max drawdown" or a blocked ticket.
  final bool drawdownGuardDisabled;

  /// False when the EA has not reported its kill-switch ceiling (terminal
  /// offline or just reconnected), so [maxAccountDrawdownPercent] is only the
  /// bridge's advisory default -- on a 4% prop-firm account it would read as
  /// 80%. Screens must show the ceiling as unknown ("--") and ignore
  /// [remainingDrawdownPercent] while this is false.
  final bool ceilingKnown;
}

/// Reply to a GET_REGIME_SNAPSHOT request: the bridge's pre-trade read of
/// the market plus which strategy it suggests deploying (see
/// vps_bridge/src/schemas/types.ts's RegimeSnapshotPayload).
///
/// Requested by the deployment screen on open, answered from the bridge's
/// cached MARKET_REGIME without touching MT5. Purely advisory -- the trader
/// can override it and deploy whatever they want (see
/// RecommendationCard's override action).
class StrategyRecommendation {
  const StrategyRecommendation({
    required this.symbol,
    required this.regime,
    required this.recommended,
    required this.adxValue,
    required this.message,
    required this.eaRegime,
    required this.atr,
    required this.smaSlopePips,
    required this.asOfMs,
    required this.ageMs,
    required this.stale,
    required this.risk,
  });

  factory StrategyRecommendation.fromJson(Map<String, dynamic> json) {
    return StrategyRecommendation(
      symbol: json['symbol'] as String? ?? '',
      regime: RecommendedRegime.fromWireValue(json['regime'] as String?),
      recommended: RecommendedStrategy.fromWireValue(json['recommended'] as String?),
      // Wire name is snake_case on this one field only, matching the
      // bridge's payload contract (same deliberate exception
      // DeployStrategyXPayload.is_dormant already makes).
      adxValue: (json['adx_value'] as num?)?.toDouble(),
      message: json['message'] as String? ?? '',
      eaRegime: RecommendedRegime.fromWireValue(json['eaRegime'] as String?),
      atr: (json['atr'] as num?)?.toDouble(),
      smaSlopePips: (json['smaSlopePips'] as num?)?.toDouble(),
      asOfMs: (json['asOfMs'] as num?)?.toInt(),
      ageMs: (json['ageMs'] as num?)?.toInt(),
      stale: json['stale'] as bool? ?? false,
      risk: RecommendationRiskBudget.fromJson(
        (json['risk'] as Map?)?.cast<String, dynamic>() ?? const <String, dynamic>{},
      ),
    );
  }

  /// The symbol this reply is about, echoed back from the request -- lets a
  /// reply that lands after the trader retyped the symbol be discarded
  /// instead of shown against the wrong market.
  final String symbol;

  final RecommendedRegime regime;
  final RecommendedStrategy recommended;

  /// Raw ADX behind the verdict, null when there was no reading to derive
  /// one from.
  final double? adxValue;

  /// Human-readable rationale, rendered verbatim by the card.
  final String message;

  /// The EA's own classification, which also weighs SMA slope and
  /// higher-timeframe confirmation. [RecommendedRegime.unknown] when the
  /// bridge had no reading.
  final RecommendedRegime eaRegime;

  final double? atr;
  final double? smaSlopePips;

  /// Epoch ms of the EA reading this verdict came from.
  final int? asOfMs;

  /// Age of that reading in ms.
  final int? ageMs;

  /// True when the reading is old enough that the bridge flagged it -- the
  /// card shows it, but with a "check MT5 is connected" caveat.
  final bool stale;

  final RecommendationRiskBudget risk;

  /// True when the engine had no usable reading, i.e. there is nothing to
  /// recommend and the card should say so rather than nudge either way.
  bool get hasVerdict => recommended != RecommendedStrategy.none;

  /// True when deploying a Strategy X grid right now is the discouraged
  /// choice -- drives the warning styling on the grid tab.
  bool get warnsAgainstGrid => recommended == RecommendedStrategy.pullbackStrategyY;
}
