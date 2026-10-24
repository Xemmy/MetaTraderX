/// Manual-ticket trade style: a risk-and-reward recipe, not a pips preset.
///
/// Picking one sets the risk % and makes Take Profit follow the stop at a
/// fixed reward:risk ratio. It carries no lot multiplier -- the lots shown
/// in the Risk row preview are the lots sent. The enum names are persisted
/// (see [ExecutionPrefs]), so they keep their original spellings; only the
/// labels and meaning changed.
enum ExecutionStrategy {
  scalper('Scalp', 0.5, 1.5),
  intraday('Day', 1.0, 2.0),
  position('Swing', 1.0, 3.0);

  const ExecutionStrategy(this.label, this.riskPercent, this.rewardRatio);

  final String label;

  /// Risk % the style applies when picked.
  final double riskPercent;

  /// Take Profit distance as a multiple of the stop distance (1 : [rewardRatio]).
  final double rewardRatio;

  static ExecutionStrategy fromName(String? name) =>
      ExecutionStrategy.values.firstWhere((s) => s.name == name, orElse: () => ExecutionStrategy.scalper);
}

/// How the trader is expressing position size. Persisted with
/// [ExecutionPrefs] so the ticket comes back up in the mode they left it in.
enum SizeMode {
  /// [ExecutionPrefs.sizeValue] is a percentage of account equity; the lots
  /// actually sent are derived from it via `RiskCalculator.calculateLotSize`
  /// against the live SL distance.
  riskPercent,

  /// [ExecutionPrefs.sizeValue] is a literal lot size, sent as-is.
  lots;

  static SizeMode fromName(String? name) =>
      SizeMode.values.firstWhere((m) => m.name == name, orElse: () => SizeMode.riskPercent);
}

/// One named SL/TP pair the trader can apply with a single tap, e.g.
/// "Tight" = 5 pip SL / 10 pip TP.
///
/// Deliberately carries **no** position size. A preset tap changes where the
/// trade is invalidated, never how much money is on the line -- that stays
/// wherever the trader set it, so applying a preset can't silently resize a
/// position they were about to fire.
class NamedPreset {
  const NamedPreset({
    required this.id,
    required this.name,
    required this.stopLossPips,
    required this.takeProfitPips,
  });

  /// Stable across renames, so the "which chip is selected" pointer in
  /// [ExecutionPrefs] survives the trader editing a preset's label.
  final String id;
  final String name;
  final double stopLossPips;
  final double takeProfitPips;

  factory NamedPreset.fromJson(Map<String, dynamic> json) {
    return NamedPreset(
      id: json['id'] as String,
      name: json['name'] as String? ?? 'Preset',
      stopLossPips: (json['stopLossPips'] as num?)?.toDouble() ?? 10.0,
      takeProfitPips: (json['takeProfitPips'] as num?)?.toDouble() ?? 20.0,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'stopLossPips': stopLossPips,
        'takeProfitPips': takeProfitPips,
      };

  NamedPreset copyWith({String? name, double? stopLossPips, double? takeProfitPips}) {
    return NamedPreset(
      id: id,
      name: name ?? this.name,
      stopLossPips: stopLossPips ?? this.stopLossPips,
      takeProfitPips: takeProfitPips ?? this.takeProfitPips,
    );
  }
}

/// Every strategy's preset chips. Presets are scoped to the *strategy*, not
/// the symbol: a "Tight" scalp means the same thing wherever it's traded, so
/// the same chip row follows the trader across markets rather than making
/// them rebuild it per symbol.
class PresetBook {
  const PresetBook(this.presetsByStrategy);

  final Map<ExecutionStrategy, List<NamedPreset>> presetsByStrategy;

  /// First-run content, so the chip row is never empty. Distances widen with
  /// the strategy's holding period.
  factory PresetBook.seeded() {
    return const PresetBook({
      ExecutionStrategy.scalper: [
        NamedPreset(id: 'scalper_tight', name: 'Tight', stopLossPips: 5, takeProfitPips: 10),
        NamedPreset(id: 'scalper_normal', name: 'Normal', stopLossPips: 10, takeProfitPips: 20),
      ],
      ExecutionStrategy.intraday: [
        NamedPreset(id: 'intraday_normal', name: 'Normal', stopLossPips: 20, takeProfitPips: 40),
        NamedPreset(id: 'intraday_wide', name: 'Wide', stopLossPips: 35, takeProfitPips: 70),
      ],
      ExecutionStrategy.position: [
        NamedPreset(id: 'position_swing', name: 'Swing', stopLossPips: 60, takeProfitPips: 120),
        NamedPreset(id: 'position_runner', name: 'Runner', stopLossPips: 100, takeProfitPips: 300),
      ],
    });
  }

  List<NamedPreset> forStrategy(ExecutionStrategy strategy) => presetsByStrategy[strategy] ?? const [];

  NamedPreset? findById(ExecutionStrategy strategy, String? id) {
    if (id == null) return null;
    for (final preset in forStrategy(strategy)) {
      if (preset.id == id) return preset;
    }
    return null;
  }

  PresetBook withPresets(ExecutionStrategy strategy, List<NamedPreset> presets) {
    return PresetBook({...presetsByStrategy, strategy: presets});
  }

  factory PresetBook.fromJson(Map<String, dynamic> json) {
    final result = <ExecutionStrategy, List<NamedPreset>>{};
    for (final strategy in ExecutionStrategy.values) {
      final raw = json[strategy.name];
      if (raw is! List) continue;
      result[strategy] = [
        for (final entry in raw)
          if (entry is Map) NamedPreset.fromJson(entry.cast<String, dynamic>()),
      ];
    }
    return PresetBook(result);
  }

  Map<String, dynamic> toJson() => {
        for (final entry in presetsByStrategy.entries) entry.key.name: [for (final p in entry.value) p.toJson()],
      };
}

/// The trader's last-used ticket settings, restored on launch. Sticky and
/// global rather than per-symbol: the previous per-symbol auto-save wrote on
/// every keystroke and raced its own async load, which is how a half-typed
/// SL or a plain default ended up overwriting a real saved preset.
class ExecutionPrefs {
  const ExecutionPrefs({
    this.strategy = ExecutionStrategy.scalper,
    this.presetId,
    this.sizeMode = SizeMode.riskPercent,
    this.sizeValue = 1.0,
  });

  final ExecutionStrategy strategy;

  /// Which chip is lit, or null when the trader has hand-edited SL/TP away
  /// from every saved preset.
  final String? presetId;
  final SizeMode sizeMode;

  /// Risk percent when [sizeMode] is [SizeMode.riskPercent], otherwise lots.
  final double sizeValue;

  factory ExecutionPrefs.fromJson(Map<String, dynamic> json) {
    return ExecutionPrefs(
      strategy: ExecutionStrategy.fromName(json['strategy'] as String?),
      presetId: json['presetId'] as String?,
      sizeMode: SizeMode.fromName(json['sizeMode'] as String?),
      sizeValue: (json['sizeValue'] as num?)?.toDouble() ?? 1.0,
    );
  }

  Map<String, dynamic> toJson() => {
        'strategy': strategy.name,
        if (presetId != null) 'presetId': presetId,
        'sizeMode': sizeMode.name,
        'sizeValue': sizeValue,
      };

  ExecutionPrefs copyWith({
    ExecutionStrategy? strategy,
    String? presetId,
    bool clearPresetId = false,
    SizeMode? sizeMode,
    double? sizeValue,
  }) {
    return ExecutionPrefs(
      strategy: strategy ?? this.strategy,
      presetId: clearPresetId ? null : (presetId ?? this.presetId),
      sizeMode: sizeMode ?? this.sizeMode,
      sizeValue: sizeValue ?? this.sizeValue,
    );
  }
}
