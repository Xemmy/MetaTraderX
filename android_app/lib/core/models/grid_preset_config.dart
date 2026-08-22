/// The Scalp Grid preset's tunable shape: how wide the ladder's step and
/// outer SL sit relative to ATR, how many levels it carries, and the Profit
/// Cycle percentages (see StrategyXGrid.mqh's GridCycleExitCheck) it arms.
///
/// One instrument's ATR and per-lot dollar volatility can differ wildly from
/// another's -- a Target/Give-back pair sized for XAUUSD can bank a BTCUSD
/// cycle off a single filled leg within minutes, which reads to the trader as
/// "my grid got cancelled" rather than "my grid banked a cycle and is
/// recycling." [GridPresetRepository] keeps one of these per
/// [SymbolCategory] so the trader can widen it for the categories that need
/// it, instead of every symbol sharing one fixed shape.
class ScalpGridPresetConfig {
  const ScalpGridPresetConfig({
    required this.stepAtrMultiplier,
    required this.slAtrMultiplier,
    required this.gridLevels,
    required this.tpPercent,
    required this.trailArmPercent,
    required this.trailGiveBackPercent,
  });

  factory ScalpGridPresetConfig.fromJson(Map<String, dynamic> json) {
    return ScalpGridPresetConfig(
      stepAtrMultiplier: (json['stepAtrMultiplier'] as num?)?.toDouble() ?? defaultConfig.stepAtrMultiplier,
      slAtrMultiplier: (json['slAtrMultiplier'] as num?)?.toDouble() ?? defaultConfig.slAtrMultiplier,
      gridLevels: json['gridLevels'] as int? ?? defaultConfig.gridLevels,
      tpPercent: (json['tpPercent'] as num?)?.toDouble() ?? defaultConfig.tpPercent,
      trailArmPercent: (json['trailArmPercent'] as num?)?.toDouble() ?? defaultConfig.trailArmPercent,
      trailGiveBackPercent: (json['trailGiveBackPercent'] as num?)?.toDouble() ?? defaultConfig.trailGiveBackPercent,
    );
  }

  /// Step distance as a multiple of ATR -- a scalp ladder wants levels close
  /// enough together that ordinary noise fills several of them.
  final double stepAtrMultiplier;

  /// Outer SL distance past the ladder's far edge, as a multiple of ATR.
  final double slAtrMultiplier;

  final int gridLevels;

  /// Profit Cycle Target, percent of account balance.
  final double tpPercent;

  /// Profit Cycle Give-back arm threshold, percent of account balance.
  final double trailArmPercent;

  /// Profit Cycle Give-back allowance, percent of the cycle's peak profit.
  final double trailGiveBackPercent;

  /// The app's historical fixed shape -- tuned by feel for calmer
  /// instruments like gold. Used to seed every category except [crypto] (see
  /// [GridPresetRepository.seeded]) and as the fallback for a symbol that
  /// doesn't categorize into any bucket.
  static const defaultConfig = ScalpGridPresetConfig(
    stepAtrMultiplier: 0.5,
    slAtrMultiplier: 2.0,
    gridLevels: 5,
    tpPercent: 0.25,
    trailArmPercent: 0.15,
    trailGiveBackPercent: 40.0,
  );

  /// Crypto's per-lot dollar volatility runs far higher than gold's, so the
  /// default shape widens the Profit Cycle percentages (a single filled leg
  /// shouldn't be able to bank a cycle in minutes) alongside the ATR
  /// multipliers. Still just a starting point -- fully editable like every
  /// other category's config.
  static const cryptoDefault = ScalpGridPresetConfig(
    stepAtrMultiplier: 0.5,
    slAtrMultiplier: 2.0,
    gridLevels: 5,
    tpPercent: 1.5,
    trailArmPercent: 1.0,
    trailGiveBackPercent: 40.0,
  );

  Map<String, dynamic> toJson() => {
        'stepAtrMultiplier': stepAtrMultiplier,
        'slAtrMultiplier': slAtrMultiplier,
        'gridLevels': gridLevels,
        'tpPercent': tpPercent,
        'trailArmPercent': trailArmPercent,
        'trailGiveBackPercent': trailGiveBackPercent,
      };

  ScalpGridPresetConfig copyWith({
    double? stepAtrMultiplier,
    double? slAtrMultiplier,
    int? gridLevels,
    double? tpPercent,
    double? trailArmPercent,
    double? trailGiveBackPercent,
  }) {
    return ScalpGridPresetConfig(
      stepAtrMultiplier: stepAtrMultiplier ?? this.stepAtrMultiplier,
      slAtrMultiplier: slAtrMultiplier ?? this.slAtrMultiplier,
      gridLevels: gridLevels ?? this.gridLevels,
      tpPercent: tpPercent ?? this.tpPercent,
      trailArmPercent: trailArmPercent ?? this.trailArmPercent,
      trailGiveBackPercent: trailGiveBackPercent ?? this.trailGiveBackPercent,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ScalpGridPresetConfig &&
      other.stepAtrMultiplier == stepAtrMultiplier &&
      other.slAtrMultiplier == slAtrMultiplier &&
      other.gridLevels == gridLevels &&
      other.tpPercent == tpPercent &&
      other.trailArmPercent == trailArmPercent &&
      other.trailGiveBackPercent == trailGiveBackPercent;

  @override
  int get hashCode =>
      Object.hash(stepAtrMultiplier, slAtrMultiplier, gridLevels, tpPercent, trailArmPercent, trailGiveBackPercent);
}
