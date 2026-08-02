/// Command Bar execution style: purely a labeled lot-sizing preference, not
/// a distinct order-routing algorithm -- [multiplier] scales the entered
/// lot size when the Cumulative Risk Preview projects a *new* trade's
/// contribution, so a trader who leaves "Scalper" selected sees a smaller
/// projected addition than the same lots typed under "Position".
enum ExecutionStrategy {
  scalper('Scalper', 1.0),
  intraday('Intraday', 1.5),
  position('Position', 2.0);

  const ExecutionStrategy(this.label, this.multiplier);

  final String label;
  final double multiplier;

  static ExecutionStrategy fromName(String? name) =>
      ExecutionStrategy.values.firstWhere((s) => s.name == name, orElse: () => ExecutionStrategy.scalper);
}

/// One symbol's saved Command Bar preset (CLAUDE.md-adjacent "Execution
/// Presets ⭐ Saved to Local Storage"): strategy, lot size, and SL/TP
/// distances in pips. Immutable -- [ExecutionPresetRepository] always
/// replaces a symbol's entry wholesale.
class ExecutionPreset {
  const ExecutionPreset({
    this.strategy = ExecutionStrategy.scalper,
    this.lots = 0.10,
    this.stopLossPips = defaultStopLossPips,
    this.takeProfitPips = 20.0,
  });

  /// Dynamic SL/TP: auto-populated whenever a symbol has no saved preset
  /// yet (CLAUDE.md-adjacent "Default 10-Pip SL").
  static const double defaultStopLossPips = 10.0;

  final ExecutionStrategy strategy;
  final double lots;
  final double stopLossPips;
  final double takeProfitPips;

  factory ExecutionPreset.fromJson(Map<String, dynamic> json) {
    return ExecutionPreset(
      strategy: ExecutionStrategy.fromName(json['strategy'] as String?),
      lots: (json['lots'] as num?)?.toDouble() ?? 0.10,
      stopLossPips: (json['stopLossPips'] as num?)?.toDouble() ?? defaultStopLossPips,
      takeProfitPips: (json['takeProfitPips'] as num?)?.toDouble() ?? 20.0,
    );
  }

  Map<String, dynamic> toJson() => {
        'strategy': strategy.name,
        'lots': lots,
        'stopLossPips': stopLossPips,
        'takeProfitPips': takeProfitPips,
      };

  ExecutionPreset copyWith({
    ExecutionStrategy? strategy,
    double? lots,
    double? stopLossPips,
    double? takeProfitPips,
  }) {
    return ExecutionPreset(
      strategy: strategy ?? this.strategy,
      lots: lots ?? this.lots,
      stopLossPips: stopLossPips ?? this.stopLossPips,
      takeProfitPips: takeProfitPips ?? this.takeProfitPips,
    );
  }
}
