/// How a grid's lots are shared across its levels -- the source of
/// DEPLOY_STRATEGY_X.lotWeights.
///
/// Every mode spends the same risk budget: the EA scales the weights so the
/// whole ladder stopping out at the outer SL costs exactly the grid's
/// Risk %. A split only decides WHERE that budget sits.
///
/// Weights are ordered NEAREST MARKET FIRST, matching the wire, so "more
/// near price" reads the same for a BUY grid (hanging below the ask) and a
/// SELL grid (standing above the bid).
enum GridLotSplitMode {
  /// The historical split: every level risks the same money, so levels
  /// nearer the stop carry more lots. Sends no weights at all.
  equalRisk('Equal risk', 'Each level risks the same money (default)'),

  /// Every level gets the same lots -- 50/50 on two levels, 33/33/33 on
  /// three, and so on.
  equalLots('Equal lots', 'Same lot size on every level'),

  /// Linearly heavier toward the level nearest price, e.g. 50/33/17 on
  /// three levels.
  nearHeavy('More near price', 'Largest lots on the first level to fill'),

  /// Linearly heavier toward the far end of the range, e.g. 17/33/50 on
  /// three levels.
  farHeavy('More far from price', 'Largest lots deepest in the range'),

  /// The trader's own per-level percentages.
  custom('Custom', 'Set the share of every level yourself');

  const GridLotSplitMode(this.label, this.description);

  final String label;
  final String description;

  /// Stable id for persistence (grid presets), independent of enum order.
  String get id => name;

  static GridLotSplitMode fromId(String? id) =>
      GridLotSplitMode.values.firstWhere((m) => m.name == id, orElse: () => GridLotSplitMode.equalRisk);
}

/// One-tap "load the split" presets. Each fixes both the level count and the
/// shares, so tapping `33/33/33` turns the form into a 3-level grid with
/// equal lots in one go.
class GridLotSplitPreset {
  const GridLotSplitPreset(this.label, this.percents);

  final String label;

  /// Share per level, nearest market first. Sums to (about) 100.
  final List<double> percents;

  int get levels => percents.length;
}

const kGridLotSplitPresets = <GridLotSplitPreset>[
  GridLotSplitPreset('50/50', [50, 50]),
  GridLotSplitPreset('33/33/33', [33.34, 33.33, 33.33]),
  GridLotSplitPreset('25×4', [25, 25, 25, 25]),
  GridLotSplitPreset('20×5', [20, 20, 20, 20, 20]),
  GridLotSplitPreset('50/30/20', [50, 30, 20]),
  GridLotSplitPreset('20/30/50', [20, 30, 50]),
  GridLotSplitPreset('40/30/20/10', [40, 30, 20, 10]),
  GridLotSplitPreset('10/20/30/40', [10, 20, 30, 40]),
];

/// A grid form's lot split: a mode plus, for [GridLotSplitMode.custom], the
/// trader's own shares.
class GridLotSplit {
  const GridLotSplit({this.mode = GridLotSplitMode.equalRisk, this.customPercents = const []});

  const GridLotSplit.equalRisk() : this();

  final GridLotSplitMode mode;

  /// Only meaningful for [GridLotSplitMode.custom]. Nearest market first.
  final List<double> customPercents;

  bool get isDefault => mode == GridLotSplitMode.equalRisk;

  /// The wire's `lotWeights` for a grid of [levels] levels, or null for the
  /// equal-risk default (and for a custom split that does not fit [levels],
  /// which the form reports as an error rather than sending).
  ///
  /// Sent as percentages of the total (each in (0, 100], summing to 100)
  /// rather than raw weights: the schema caps a single weight at 100, which
  /// a linear ramp over a long ladder would otherwise exceed.
  List<double>? weightsFor(int levels) {
    final raw = _rawWeights(levels);
    if (raw == null) return null;
    final total = raw.fold<double>(0, (sum, w) => sum + w);
    if (total <= 0) return null;
    return [for (final w in raw) w / total * 100];
  }

  List<double>? _rawWeights(int levels) {
    if (levels < 2) return null;
    switch (mode) {
      case GridLotSplitMode.equalRisk:
        return null;
      case GridLotSplitMode.equalLots:
        return List<double>.filled(levels, 1);
      case GridLotSplitMode.nearHeavy:
        return [for (var i = 0; i < levels; i++) (levels - i).toDouble()];
      case GridLotSplitMode.farHeavy:
        return [for (var i = 0; i < levels; i++) (i + 1).toDouble()];
      case GridLotSplitMode.custom:
        if (customPercents.length != levels) return null;
        if (customPercents.any((p) => p <= 0)) return null;
        return List<double>.of(customPercents);
    }
  }

  /// The same weights as whole-number percentages of the total, for display
  /// ("50 / 30 / 20"). Empty for the equal-risk default.
  List<double> percentsFor(int levels) => weightsFor(levels) ?? const [];

  /// Why this split cannot be sent for a grid of [levels] levels, or null
  /// when it can.
  String? validate(int levels) {
    if (mode != GridLotSplitMode.custom) return null;
    if (customPercents.length != levels) {
      return 'Custom split has ${customPercents.length} share(s) but the grid has $levels level(s)';
    }
    if (customPercents.any((p) => p <= 0)) return 'Every level needs a share above 0%';
    return null;
  }

  GridLotSplit copyWith({GridLotSplitMode? mode, List<double>? customPercents}) =>
      GridLotSplit(mode: mode ?? this.mode, customPercents: customPercents ?? this.customPercents);

  /// A preset loaded as a custom split, so the form can show and edit the
  /// exact shares it put in.
  factory GridLotSplit.fromPreset(GridLotSplitPreset preset) =>
      GridLotSplit(mode: GridLotSplitMode.custom, customPercents: List<double>.of(preset.percents));

  Map<String, Object?> toJson() => {
    'mode': mode.id,
    if (mode == GridLotSplitMode.custom) 'customPercents': customPercents,
  };

  /// Tolerant of anything malformed -- falls back to the equal-risk default
  /// rather than failing a whole preset book load.
  factory GridLotSplit.fromJson(Object? json) {
    if (json is! Map) return const GridLotSplit();
    final mode = GridLotSplitMode.fromId(json['mode'] as String?);
    final raw = json['customPercents'];
    final percents = raw is List
        ? [
            for (final p in raw)
              if (p is num) p.toDouble(),
          ]
        : const <double>[];
    return GridLotSplit(mode: mode, customPercents: percents);
  }

  @override
  bool operator ==(Object other) =>
      other is GridLotSplit && other.mode == mode && _listEquals(other.customPercents, customPercents);

  @override
  int get hashCode => Object.hash(mode, Object.hashAll(customPercents));
}

bool _listEquals(List<double> a, List<double> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
