/// Mirrors vps_bridge/src/schemas/setEaConfig.schema.ts.
///
/// A runtime override of the EA's Rescue Hedge tuning. Every field is
/// optional -- a partial update is the normal case, and an omitted field is
/// left exactly as it was.
///
/// There is deliberately no `magicOffset`, `adoptForeignMagic`,
/// `minSlSpreadMult` or `maxMarginFraction` field. Those are unrepresentable
/// rather than merely rejected, the same technique that keeps `side` and
/// `volume` off [RescueHedgePayload]: `magicOffset` in particular would make
/// every open hedge unrecognisable to the EA, orphaning positions that still
/// carry stops.
///
/// Applies to rescues armed from now on. Rescues already running keep what
/// they were armed with, except that lowering `maxCyclesCeiling` re-clamps
/// them -- which can only ever refuse a further hedge, never close one.
library;

class SetEaConfigPayload {
  const SetEaConfigPayload({
    this.requestId,
    this.maxConcurrent,
    this.defaultHedgeRatio,
    this.defaultHedgeSlDistance,
    this.defaultHarvest,
    this.defaultHarvestGiveBackPct,
    this.defaultDeleverage,
    this.defaultDeleverageReinvestPct,
    this.rehedgeUsd,
    this.maxCyclesCeiling,
    this.maxHedgesCeiling,
    this.maxLossMoney,
  });

  /// Echoed back on the answering EA_CONFIG, so a pending write settles on
  /// its own confirmation rather than on any later frame.
  final String? requestId;

  final int? maxConcurrent;
  final double? defaultHedgeRatio;

  /// The FALLBACK stop distance, used only when the EA can't read live ATR.
  final double? defaultHedgeSlDistance;
  final double? defaultHarvest;

  /// Percent of a hedge's peak profit that, once given back, banks it.
  final double? defaultHarvestGiveBackPct;

  /// Whether newly armed rescues spend banked profit retiring host volume.
  /// Not a draft-map entry -- see [fromDraft]'s `deleverageDraft` parameter.
  final bool? defaultDeleverage;

  /// Percent of each banked harvest spent on that shave.
  final double? defaultDeleverageReinvestPct;

  final double? rehedgeUsd;
  final int? maxCyclesCeiling;
  final int? maxHedgesCeiling;
  final double? maxLossMoney;

  /// Whether this carries any change at all. The schema sets
  /// `minProperties: 1` on the rescue object, so an empty update is refused
  /// rather than treated as a no-op read.
  bool get isEmpty => _rescue().isEmpty;

  Map<String, Object?> _rescue() => {
        if (maxConcurrent != null) 'maxConcurrent': maxConcurrent,
        if (defaultHedgeRatio != null) 'defaultHedgeRatio': defaultHedgeRatio,
        if (defaultHedgeSlDistance != null) 'defaultHedgeSlDistance': defaultHedgeSlDistance,
        if (defaultHarvest != null) 'defaultHarvest': defaultHarvest,
        if (defaultHarvestGiveBackPct != null) 'defaultHarvestGiveBackPct': defaultHarvestGiveBackPct,
        if (defaultDeleverage != null) 'defaultDeleverage': defaultDeleverage,
        if (defaultDeleverageReinvestPct != null)
          'defaultDeleverageReinvestPct': defaultDeleverageReinvestPct,
        if (rehedgeUsd != null) 'rehedgeUsd': rehedgeUsd,
        if (maxCyclesCeiling != null) 'maxCyclesCeiling': maxCyclesCeiling,
        if (maxHedgesCeiling != null) 'maxHedgesCeiling': maxHedgesCeiling,
        if (maxLossMoney != null) 'maxLossMoney': maxLossMoney,
      };

  Map<String, Object?> toJson() => {
        if (requestId != null) 'requestId': requestId,
        'rescue': _rescue(),
      };

  /// Builds a payload from a draft keyed by wire name, dropping anything the
  /// EA didn't list as settable so a stale UI cannot send a field this build
  /// would reject outright.
  ///
  /// [deleverageDraft] is separate from [draft] because it is a bool, not a
  /// double -- `draft` is strictly `Map<String, double>`, the shape every
  /// numeric EA Tuning row's edit collects into. Null means "no change
  /// staged", exactly like an absent key in [draft].
  static SetEaConfigPayload fromDraft(
    Map<String, double> draft, {
    String? requestId,
    required List<String> settable,
    bool? deleverageDraft,
  }) {
    double? pick(String key) => settable.contains(key) ? draft[key] : null;
    return SetEaConfigPayload(
      requestId: requestId,
      maxConcurrent: pick('maxConcurrent')?.round(),
      defaultHedgeRatio: pick('defaultHedgeRatio'),
      defaultHedgeSlDistance: pick('defaultHedgeSlDistance'),
      defaultHarvest: pick('defaultHarvest'),
      defaultHarvestGiveBackPct: pick('defaultHarvestGiveBackPct'),
      defaultDeleverage: settable.contains('defaultDeleverage') ? deleverageDraft : null,
      defaultDeleverageReinvestPct: pick('defaultDeleverageReinvestPct'),
      rehedgeUsd: pick('rehedgeUsd'),
      maxCyclesCeiling: pick('maxCyclesCeiling')?.round(),
      maxHedgesCeiling: pick('maxHedgesCeiling')?.round(),
      maxLossMoney: pick('maxLossMoney'),
    );
  }
}
