/// Mirrors the EA_CONFIG broadcast built by RescueHedge.mqh's SendEaConfig.
///
/// The EA's Rescue Hedge tuning as it is *actually running*, which the app
/// must never guess at: every value shown in the EA Tuning section comes
/// from here, and a change is only reflected once the EA confirms it.
///
/// Parsing is deliberately tolerant of missing `bounds`/`settable`/`notes`.
/// An EA build older than one of those fields should degrade to read-only
/// rather than throw -- the section still has something honest to show.
library;

/// The inclusive bound the EA re-clamps one field against.
///
/// Carried on the wire rather than hardcoded app-side so validation tracks
/// the EA's real limits instead of a copy that can silently drift.
class EaConfigBound {
  const EaConfigBound({required this.min, required this.max});

  final double min;
  final double max;

  static EaConfigBound? fromJson(Object? json) {
    if (json is! Map) return null;
    final min = (json['min'] as num?)?.toDouble();
    final max = (json['max'] as num?)?.toDouble();
    if (min == null || max == null) return null;
    return EaConfigBound(min: min, max: max);
  }

  /// Whether [value] is inside this bound, used to validate before sending.
  bool contains(double value) => value >= min && value <= max;
}

/// One snapshot of the rescue tuning -- either what is running
/// (`effective`) or what MT5's Inputs dialog seeded (`seed`).
class EaRescueConfigValues {
  const EaRescueConfigValues({
    required this.maxConcurrent,
    required this.defaultHedgeRatio,
    required this.defaultHedgeSlDistance,
    required this.defaultHarvest,
    required this.defaultHarvestGiveBackPct,
    required this.defaultDeleverage,
    required this.defaultDeleverageReinvestPct,
    required this.rehedgeUsd,
    required this.maxCyclesCeiling,
    required this.maxHedgesCeiling,
    required this.maxLossMoney,
    required this.maxMarginFraction,
    required this.minSlSpreadMult,
    required this.submitTimeoutMs,
    required this.closeTimeoutSec,
    required this.maxFailedSubmits,
    required this.magicOffset,
    required this.adoptForeignMagic,
  });

  // Settable over the wire.
  final int maxConcurrent;
  final double defaultHedgeRatio;

  /// FALLBACK stop distance only. The EA derives the real default from live
  /// ATR and uses this flat figure only when ATR isn't ready. A UI calling
  /// this "the stop distance" would be misleading.
  final double defaultHedgeSlDistance;
  /// Profit FLOOR that arms the give-back ratchet, not a take-profit. 0
  /// leaves the EA's Chandelier trail as the only harvest timing.
  final double defaultHarvest;

  /// Percent of a hedge's peak profit that, once given back, banks it --
  /// never below [defaultHarvest].
  final double defaultHarvestGiveBackPct;

  /// Whether newly armed rescues spend banked profit retiring host volume.
  /// Never retroactive: it seeds future arms only, because switching it on
  /// mid-rescue would make a settings edit start closing a position.
  final bool defaultDeleverage;

  /// Percent of each banked harvest spent on that shave.
  final double defaultDeleverageReinvestPct;

  final double rehedgeUsd;
  final int maxCyclesCeiling;
  final int maxHedgesCeiling;
  final double maxLossMoney;

  // Reported read-only: compile/restart only. See setEaConfig.schema.ts for
  // why each is deliberately not settable.
  final double maxMarginFraction;
  final double minSlSpreadMult;
  final int submitTimeoutMs;
  final int closeTimeoutSec;
  final int maxFailedSubmits;
  final int magicOffset;
  final bool adoptForeignMagic;

  static EaRescueConfigValues? fromJson(Object? json) {
    if (json is! Map) return null;
    double d(String key) => (json[key] as num?)?.toDouble() ?? 0;
    int i(String key) => (json[key] as num?)?.toInt() ?? 0;
    return EaRescueConfigValues(
      maxConcurrent: i('maxConcurrent'),
      defaultHedgeRatio: d('defaultHedgeRatio'),
      // `defaultHedgeSlUsd` is the pre-rename spelling. Read as a fallback so
      // an EA build older than the rename still populates the row rather than
      // reporting a confident 0.
      defaultHedgeSlDistance:
          json.containsKey('defaultHedgeSlDistance') ? d('defaultHedgeSlDistance') : d('defaultHedgeSlUsd'),
      defaultHarvest: d('defaultHarvest'),
      defaultHarvestGiveBackPct: d('defaultHarvestGiveBackPct'),
      defaultDeleverage: json['defaultDeleverage'] == true,
      defaultDeleverageReinvestPct: d('defaultDeleverageReinvestPct'),
      rehedgeUsd: d('rehedgeUsd'),
      maxCyclesCeiling: i('maxCyclesCeiling'),
      maxHedgesCeiling: i('maxHedgesCeiling'),
      maxLossMoney: d('maxLossMoney'),
      maxMarginFraction: d('maxMarginFraction'),
      minSlSpreadMult: d('minSlSpreadMult'),
      submitTimeoutMs: i('submitTimeoutMs'),
      closeTimeoutSec: i('closeTimeoutSec'),
      maxFailedSubmits: i('maxFailedSubmits'),
      magicOffset: i('magicOffset'),
      adoptForeignMagic: json['adoptForeignMagic'] == true,
    );
  }

  /// Reads one settable field by its wire key, so the UI can drive rows from
  /// [EaConfigPayload.settable] rather than a second hardcoded list that
  /// could disagree with the EA about what exists.
  double? valueFor(String key) => switch (key) {
        'maxConcurrent' => maxConcurrent.toDouble(),
        'defaultHedgeRatio' => defaultHedgeRatio,
        'defaultHedgeSlDistance' => defaultHedgeSlDistance,
        'defaultHarvest' => defaultHarvest,
        'defaultHarvestGiveBackPct' => defaultHarvestGiveBackPct,
        // defaultDeleverage is a switch, not a number: it is settable but
        // has no numeric value or bounds, so it is deliberately absent here
        // and the UI renders it as a toggle rather than a slider row.
        'defaultDeleverageReinvestPct' => defaultDeleverageReinvestPct,
        'rehedgeUsd' => rehedgeUsd,
        'maxCyclesCeiling' => maxCyclesCeiling.toDouble(),
        'maxHedgesCeiling' => maxHedgesCeiling.toDouble(),
        'maxLossMoney' => maxLossMoney,
        _ => null,
      };
}

/// Mirrors the `killSwitch` group of an EA_CONFIG broadcast: the runtime
/// state of BridgeEA.mq5's account-level equity kill-switch
/// (CheckEquityKillSwitch). Both fields apply LIVE the instant a
/// SET_EA_CONFIG lands -- neither one is itself an action, they only change
/// what a FUTURE trip does, so there is no arm-time snapshot distinction to
/// draw the way there is for the rescue tuning above.
class EaKillSwitchConfigValues {
  const EaKillSwitchConfigValues({
    required this.maxDrawdownPercent,
    required this.preferHedgeOnTrip,
  });

  /// Equity floor as percent of peak equity. Clamped EA-side to [1, 25].
  final double maxDrawdownPercent;

  /// Whether a trip freezes each owned position with an opposite-side hedge
  /// instead of closing it outright. Only takes effect on a HEDGING-mode
  /// account -- on NETTING/EXCHANGE the EA closes regardless, because an
  /// opposite order there reduces the position rather than hedging it.
  final bool preferHedgeOnTrip;

  static EaKillSwitchConfigValues? fromJson(Object? json) {
    if (json is! Map) return null;
    final maxDrawdownPercent = (json['maxDrawdownPercent'] as num?)?.toDouble();
    if (maxDrawdownPercent == null) return null;
    return EaKillSwitchConfigValues(
      maxDrawdownPercent: maxDrawdownPercent,
      preferHedgeOnTrip: json['preferHedgeOnTrip'] == true,
    );
  }
}

/// Mirrors the `gridBreakeven` group of an EA_CONFIG broadcast: the runtime
/// state of the Grid Breakeven Lock (StrategyXGrid.mqh's
/// GridBreakevenUpdate), which moves a Strategy X GRID leg's stop to that
/// leg's own fee-inclusive breakeven once the leg itself is far enough into
/// profit.
///
/// All three apply LIVE, for the same reason the kill-switch pair above does:
/// none of them is itself an action, they only decide whether a FUTURE sweep
/// moves a stop -- and that sweep never loosens a stop that is already
/// tighter, so a leg the Chandelier trail has already tightened keeps the
/// trail's stop.
class EaGridBreakevenConfigValues {
  const EaGridBreakevenConfigValues({
    required this.enabled,
    required this.triggerPoints,
    required this.triggerMoney,
  });

  final bool enabled;

  /// Per-leg profit in points that moves that leg to its own breakeven.
  /// 0 means this trigger is off, not "immediately".
  final double triggerPoints;

  /// The same trigger in account currency, counting P&L + swap + commission.
  /// 0 means this trigger is off.
  final double triggerMoney;

  /// True when the switch is on but neither threshold can ever be met, so no
  /// leg will be moved. Worth saying out loud in the UI rather than showing a
  /// switch that reads as armed and does nothing.
  bool get armsNothing => enabled && triggerPoints <= 0 && triggerMoney <= 0;

  static EaGridBreakevenConfigValues? fromJson(Object? json) {
    if (json is! Map) return null;
    // Unlike the kill-switch's maxDrawdownPercent there is no field whose
    // absence should void the whole group: `enabled` alone is meaningful, and
    // both numerics legitimately default to 0 ("that trigger is off").
    return EaGridBreakevenConfigValues(
      enabled: json['enabled'] == true,
      triggerPoints: (json['triggerPoints'] as num?)?.toDouble() ?? 0,
      triggerMoney: (json['triggerMoney'] as num?)?.toDouble() ?? 0,
    );
  }
}

class EaConfigPayload {
  const EaConfigPayload({
    required this.effective,
    required this.seed,
    required this.settable,
    required this.bounds,
    required this.activeRescues,
    required this.persisted,
    required this.timestamp,
    this.requestId,
    this.notes = const [],
    this.killSwitchEffective,
    this.killSwitchSeed,
    this.killSwitchSettable = const [],
    this.killSwitchBounds = const {},
    this.gridBreakevenEffective,
    this.gridBreakevenSeed,
    this.gridBreakevenSettable = const [],
    this.gridBreakevenBounds = const {},
  });

  /// What the EA is running right now.
  final EaRescueConfigValues effective;

  /// The OnInit-clamped values from MT5's Inputs dialog. Where this differs
  /// from [effective] a runtime override is in force -- which is what the
  /// UI labels as overridden, and what "revert" restores.
  final EaRescueConfigValues seed;

  /// Wire keys this EA build accepts a change to. Empty means read-only,
  /// which is how an older build degrades.
  final List<String> settable;
  final Map<String, EaConfigBound> bounds;

  /// The account-level equity kill-switch's runtime state. Null when the EA
  /// build predates it -- the same "degrade to read-only" stance the whole
  /// file takes for a missing `bounds`/`settable`/`notes`.
  final EaKillSwitchConfigValues? killSwitchEffective;
  final EaKillSwitchConfigValues? killSwitchSeed;
  final List<String> killSwitchSettable;
  final Map<String, EaConfigBound> killSwitchBounds;

  bool isKillSwitchSettable(String key) => killSwitchSettable.contains(key);

  /// The Grid Breakeven Lock's runtime state. Null when the EA build predates
  /// the feature -- same "degrade to not reported" stance as the kill-switch
  /// above, so an older EA shows the section as unavailable rather than as a
  /// confident "off".
  final EaGridBreakevenConfigValues? gridBreakevenEffective;
  final EaGridBreakevenConfigValues? gridBreakevenSeed;
  final List<String> gridBreakevenSettable;
  final Map<String, EaConfigBound> gridBreakevenBounds;

  bool isGridBreakevenSettable(String key) => gridBreakevenSettable.contains(key);

  /// How many rescues are running, so the UI can say what a change won't affect.
  final int activeRescues;

  /// False today: overrides live in the EA's RAM and a restart reverts to
  /// the Inputs dialog. Carried explicitly so the UI states the EA's fact.
  final bool persisted;

  /// Echoed only when answering a SET_EA_CONFIG, so a pending write settles
  /// on its own confirmation rather than on any later frame.
  final String? requestId;

  /// Values the EA did not honour verbatim, e.g. "maxCyclesCeiling 40 clamped to 20".
  final List<String> notes;
  final int timestamp;

  bool isOverridden(String key) {
    final now = effective.valueFor(key);
    final was = seed.valueFor(key);
    if (now == null || was == null) return false;
    return now != was;
  }

  bool isSettable(String key) => settable.contains(key);

  static EaConfigPayload? fromJson(Map<String, dynamic> json) {
    final rescue = json['rescue'];
    if (rescue is! Map) return null;
    final effective = EaRescueConfigValues.fromJson(rescue['effective']);
    final seed = EaRescueConfigValues.fromJson(rescue['seed']);
    if (effective == null || seed == null) return null;

    final bounds = <String, EaConfigBound>{};
    final rawBounds = rescue['bounds'];
    if (rawBounds is Map) {
      rawBounds.forEach((key, value) {
        final bound = EaConfigBound.fromJson(value);
        if (bound != null) bounds[key.toString()] = bound;
      });
    }

    final killSwitch = json['killSwitch'];
    EaKillSwitchConfigValues? killSwitchEffective;
    EaKillSwitchConfigValues? killSwitchSeed;
    var killSwitchSettable = const <String>[];
    var killSwitchBounds = const <String, EaConfigBound>{};
    if (killSwitch is Map) {
      killSwitchEffective = EaKillSwitchConfigValues.fromJson(killSwitch['effective']);
      killSwitchSeed = EaKillSwitchConfigValues.fromJson(killSwitch['seed']);
      killSwitchSettable =
          (killSwitch['settable'] as List?)?.map((e) => e.toString()).toList() ?? const [];
      final rawKillSwitchBounds = killSwitch['bounds'];
      if (rawKillSwitchBounds is Map) {
        final parsed = <String, EaConfigBound>{};
        rawKillSwitchBounds.forEach((key, value) {
          final bound = EaConfigBound.fromJson(value);
          if (bound != null) parsed[key.toString()] = bound;
        });
        killSwitchBounds = parsed;
      }
    }

    final gridBreakeven = json['gridBreakeven'];
    EaGridBreakevenConfigValues? gridBreakevenEffective;
    EaGridBreakevenConfigValues? gridBreakevenSeed;
    var gridBreakevenSettable = const <String>[];
    var gridBreakevenBounds = const <String, EaConfigBound>{};
    if (gridBreakeven is Map) {
      gridBreakevenEffective = EaGridBreakevenConfigValues.fromJson(gridBreakeven['effective']);
      gridBreakevenSeed = EaGridBreakevenConfigValues.fromJson(gridBreakeven['seed']);
      gridBreakevenSettable =
          (gridBreakeven['settable'] as List?)?.map((e) => e.toString()).toList() ?? const [];
      final rawGridBreakevenBounds = gridBreakeven['bounds'];
      if (rawGridBreakevenBounds is Map) {
        final parsed = <String, EaConfigBound>{};
        rawGridBreakevenBounds.forEach((key, value) {
          final bound = EaConfigBound.fromJson(value);
          if (bound != null) parsed[key.toString()] = bound;
        });
        gridBreakevenBounds = parsed;
      }
    }

    return EaConfigPayload(
      effective: effective,
      seed: seed,
      settable: (rescue['settable'] as List?)?.map((e) => e.toString()).toList() ?? const [],
      bounds: bounds,
      activeRescues: (json['activeRescues'] as num?)?.toInt() ?? 0,
      persisted: json['persisted'] == true,
      requestId: json['requestId'] as String?,
      notes: (json['notes'] as List?)?.map((e) => e.toString()).toList() ?? const [],
      timestamp: (json['timestamp'] as num?)?.toInt() ?? 0,
      killSwitchEffective: killSwitchEffective,
      killSwitchSeed: killSwitchSeed,
      killSwitchSettable: killSwitchSettable,
      killSwitchBounds: killSwitchBounds,
      gridBreakevenEffective: gridBreakevenEffective,
      gridBreakevenSeed: gridBreakevenSeed,
      gridBreakevenSettable: gridBreakevenSettable,
      gridBreakevenBounds: gridBreakevenBounds,
    );
  }
}
