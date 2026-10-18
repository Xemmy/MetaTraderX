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

import 'set_global_breakeven_trail.dart';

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

  /// Equity floor as percent of peak equity. Clamped EA-side to 0 (disabled)
  /// or [1, 99].
  final double maxDrawdownPercent;

  /// True when the trader has disabled the kill-switch entirely. Screens
  /// must render an explicit "disabled" warning here rather than treating
  /// 0 as a real, enforced ceiling.
  bool get disabled => maxDrawdownPercent <= 0;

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

/// Mirrors the `basketScope` group of an EA_CONFIG broadcast: which positions
/// a basket COMMAND may write to (BridgeEA.mq5's `IsCommandableMagic`).
///
/// Both false is the default, and reproduces exactly what every basket command
/// did before this group existed -- only positions the EA opened itself. That
/// is why hand-opened trades were untouched by Global Basket Breakeven, Panic
/// Break-Even and "Modify SL/TP for every position": all three walk the
/// position list behind this predicate.
///
/// Applies LIVE, and narrowing is as safe as widening: a stop the EA already
/// wrote to a hand-opened position simply stays put, back under the trader's
/// own management.
class EaBasketScopeConfigValues {
  const EaBasketScopeConfigValues({
    required this.includeManual,
    required this.includeForeign,
  });

  /// Basket commands may act on positions opened by hand in MT5 (magic 0).
  final bool includeManual;

  /// They may also act on another EA's positions. The EA refuses this unless
  /// [includeManual] is on too, so the widest scope is never one switch away.
  final bool includeForeign;

  /// The EA's own wire vocabulary for the same three states, so the UI and the
  /// BASKET_STATUS `basketScope` field can be compared without a second
  /// spelling of the mapping.
  String get wireName {
    if (includeForeign) return 'ALL';
    if (includeManual) return 'EA_MANUAL';
    return 'EA';
  }

  /// True when a basket command reaches beyond this EA's own positions.
  bool get includesUnmanaged => includeManual || includeForeign;

  static EaBasketScopeConfigValues? fromJson(Object? json) {
    if (json is! Map) return null;
    // Absent means false: an EA reporting the group at all reports both fields,
    // and "off" is the safe reading either way.
    return EaBasketScopeConfigValues(
      includeManual: json['includeManual'] == true,
      includeForeign: json['includeForeign'] == true,
    );
  }
}

/// Mirrors the `globalBreakeven` group of an EA_CONFIG broadcast: the money
/// threshold at which Global Basket Breakeven locks every winning leg to its
/// own fee-inclusive breakeven.
///
/// The on/off switch is not here -- that stays on SET_GLOBAL_BREAKEVEN. Only
/// the threshold lives in this group, and until it did there was no way to see
/// or change the number the feature was waiting for, which is most of why an
/// enabled-but-never-firing lock read as broken.
class EaGlobalBreakevenConfigValues {
  const EaGlobalBreakevenConfigValues({required this.thresholdMoney});

  /// Total in-scope basket floating profit that arms the lock. Always > 0.
  final double thresholdMoney;

  static EaGlobalBreakevenConfigValues? fromJson(Object? json) {
    if (json is! Map) return null;
    final threshold = (json['thresholdMoney'] as num?)?.toDouble();
    // Unlike the grid triggers, 0 is not a meaningful "off" here -- a zero
    // threshold would arm the sweep permanently, so the EA never sends one.
    // Treat a missing or non-positive value as "not reported".
    if (threshold == null || threshold <= 0) return null;
    return EaGlobalBreakevenConfigValues(thresholdMoney: threshold);
  }
}

/// Mirrors the `globalBreakevenTrail` group of an EA_CONFIG broadcast: Trail
/// Past Breakeven, the trailing stop layered on top of Global Basket
/// Breakeven's lock.
///
/// Unlike [EaGlobalBreakevenConfigValues], the on/off switch IS here: the
/// trail's switch is persisted with the rest of the group, and the Dashboard's
/// quick toggle (SET_GLOBAL_BREAKEVEN_TRAIL) writes the same EA state.
class EaGlobalBreakevenTrailConfigValues {
  const EaGlobalBreakevenTrailConfigValues({
    required this.enabled,
    required this.stepPips,
    required this.distancePips,
    required this.coverage,
  });

  final bool enabled;

  /// Minimum stop improvement, in pips, before the trail moves a stop again.
  final double stepPips;

  /// Extra pips between price and the trailed stop, on top of the
  /// fee-inclusive offset. 0 is the original trail, hugging price.
  final double distancePips;

  final BreakevenTrailCoverage coverage;

  static EaGlobalBreakevenTrailConfigValues? fromJson(Object? json) {
    if (json is! Map) return null;
    final enabled = json['enabled'];
    final stepPips = (json['stepPips'] as num?)?.toDouble();
    final distancePips = (json['distancePips'] as num?)?.toDouble();
    final wireCoverage = json['coverage'];
    // Exact match only. BreakevenTrailCoverage.fromWire reads anything
    // unknown as "all" because that is what an EA without the field does --
    // but this group always names its coverage, so an unknown one means
    // something is wrong, not "all".
    BreakevenTrailCoverage? coverage;
    for (final c in BreakevenTrailCoverage.values) {
      if (c.wireValue == wireCoverage) coverage = c;
    }
    // All four are needed, same reasoning as the guards: a switch without the
    // step it trails by, or a step without knowing whether it is in force, is
    // a confident half-truth. A step is never 0 (the EA floors it at 0.1); a
    // distance of 0 is real. Missing or malformed means "not reported".
    if (enabled is! bool ||
        stepPips == null ||
        stepPips <= 0 ||
        distancePips == null ||
        distancePips < 0 ||
        coverage == null) {
      return null;
    }
    return EaGlobalBreakevenTrailConfigValues(
      enabled: enabled,
      stepPips: stepPips,
      distancePips: distancePips,
      coverage: coverage,
    );
  }
}

/// Mirrors the `manualRiskGuard` group of an EA_CONFIG broadcast: automatic
/// SL on positions opened by hand (mt5_ea/ManualRiskGuard.mqh).
class EaManualRiskGuardConfigValues {
  const EaManualRiskGuardConfigValues({
    required this.enabled,
    required this.riskPercent,
    this.virtual = false,
  });

  final bool enabled;

  /// Budget per symbol + side, percent of balance.
  final double riskPercent;

  /// Whether the stops this guard writes are held inside the EA (virtual,
  /// mt5_ea/VirtualSlTp.mqh) rather than at the broker. False when absent --
  /// an EA build older than the per-guard switch has no such field, and also
  /// omits `virtual` from `settable`, which is what hides the switch.
  final bool virtual;

  static EaManualRiskGuardConfigValues? fromJson(Object? json) {
    if (json is! Map) return null;
    final enabled = json['enabled'];
    final riskPercent = (json['riskPercent'] as num?)?.toDouble();
    // Both are needed: showing "on" without the percent it enforces, or a
    // percent without knowing whether it is enforced, would be a confident
    // half-truth. Missing means "not reported".
    if (enabled is! bool || riskPercent == null || riskPercent <= 0) return null;
    return EaManualRiskGuardConfigValues(
      enabled: enabled,
      riskPercent: riskPercent,
      virtual: json['virtual'] == true,
    );
  }
}

/// How the Manual TP Guard places its take profit -- the wire's `mode`.
enum ManualTpMode {
  /// X pips from the group's volume-weighted average entry.
  pips('PIPS'),

  /// Where the whole group's profit equals a fixed amount of account currency.
  money('MONEY');

  const ManualTpMode(this.wireValue);

  final String wireValue;

  /// Null for anything the app doesn't know, so the caller can treat the
  /// group as "not reported" rather than guess a mode.
  static ManualTpMode? fromWire(Object? wire) {
    for (final mode in ManualTpMode.values) {
      if (mode.wireValue == wire) return mode;
    }
    return null;
  }
}

/// Mirrors the `manualTpGuard` group of an EA_CONFIG broadcast: automatic
/// TP on positions opened by hand (mt5_ea/ManualTpGuard.mqh).
class EaManualTpGuardConfigValues {
  const EaManualTpGuardConfigValues({
    required this.enabled,
    required this.mode,
    required this.pips,
    required this.money,
    this.virtual = false,
  });

  final bool enabled;
  final ManualTpMode mode;

  /// Whether the TPs this guard writes are held inside the EA (virtual) rather
  /// than at the broker. False when absent (older EA build), same as the risk
  /// guard's [EaManualRiskGuardConfigValues.virtual].
  final bool virtual;

  /// Pip distance from the average entry. Kept even while [mode] is money.
  final double pips;

  /// Group profit target, account currency. Kept even while [mode] is pips.
  final double money;

  /// The value [mode] puts in force.
  double get activeValue => mode == ManualTpMode.money ? money : pips;

  static EaManualTpGuardConfigValues? fromJson(Object? json) {
    if (json is! Map) return null;
    final enabled = json['enabled'];
    final mode = ManualTpMode.fromWire(json['mode']);
    final pips = (json['pips'] as num?)?.toDouble();
    final money = (json['money'] as num?)?.toDouble();
    // All four are needed, same reasoning as the risk guard: a mode without
    // its value, or a value without knowing whether it is enforced, is a
    // confident half-truth. Missing or unknown means "not reported".
    if (enabled is! bool || mode == null || pips == null || pips <= 0 || money == null || money <= 0) {
      return null;
    }
    return EaManualTpGuardConfigValues(
      enabled: enabled,
      mode: mode,
      pips: pips,
      money: money,
      virtual: json['virtual'] == true,
    );
  }
}

/// Candle timeframe for Close on Reversal's reversal-bar signal -- the wire's
/// `timeframe`. Deliberately only small ones: the point of the signal is to
/// react close to the turn.
enum ReversalTimeframe {
  m1('M1'),
  m5('M5'),
  m15('M15');

  const ReversalTimeframe(this.wireValue);

  final String wireValue;

  static ReversalTimeframe? fromWire(Object? wire) {
    for (final tf in ReversalTimeframe.values) {
      if (tf.wireValue == wire) return tf;
    }
    return null;
  }
}

/// Mirrors the `reversalGuard` group of an EA_CONFIG broadcast: Close on
/// Reversal (mt5_ea/ReversalGuard.mqh). An armed symbol + side group closes
/// in full while still in profit when it gives back [givebackPercent] of its
/// peak, or -- with [candleSignal] -- when a closed [timeframe] bar breaks
/// against it. Never below [lockMoney], never at a loss.
class EaReversalGuardConfigValues {
  const EaReversalGuardConfigValues({
    required this.enabled,
    required this.armMoney,
    required this.givebackPercent,
    required this.lockMoney,
    required this.candleSignal,
    required this.timeframe,
    required this.minBodyPoints,
  });

  final bool enabled;

  /// Group net profit (account currency) that arms the guard.
  final double armMoney;

  /// Percent of the peak profit that may be given back before closing.
  final double givebackPercent;

  /// Minimum net profit kept; below it the guard stands aside.
  final double lockMoney;

  final bool candleSignal;
  final ReversalTimeframe timeframe;

  /// Reversal bars with a smaller body (points) are ignored; 0 = any.
  final double minBodyPoints;

  static EaReversalGuardConfigValues? fromJson(Object? json) {
    if (json is! Map) return null;
    final enabled = json['enabled'];
    final arm = (json['armMoney'] as num?)?.toDouble();
    final give = (json['givebackPercent'] as num?)?.toDouble();
    final lock = (json['lockMoney'] as num?)?.toDouble();
    final candle = json['candleSignal'];
    final tf = ReversalTimeframe.fromWire(json['timeframe']);
    // Same all-or-nothing reading as the guards above: a partial group would
    // let the app show a confident half-truth about when trades get closed.
    if (enabled is! bool || arm == null || give == null || lock == null || candle is! bool || tf == null) {
      return null;
    }
    return EaReversalGuardConfigValues(
      enabled: enabled,
      armMoney: arm,
      givebackPercent: give,
      lockMoney: lock,
      candleSignal: candle,
      timeframe: tf,
      minBodyPoints: (json['minBodyPoints'] as num?)?.toDouble() ?? 0,
    );
  }
}

/// Mirrors the `virtualSlTp` group of an EA_CONFIG broadcast: whether the EA
/// holds the SL/TP of new hand-opened / app-placed positions itself instead of
/// at the broker (mt5_ea/VirtualSlTp.mqh). The switch only gates creating new
/// levels; a level already held stays enforced after it goes off.
class EaVirtualSlTpConfigValues {
  const EaVirtualSlTpConfigValues({required this.enabled});

  final bool enabled;

  static EaVirtualSlTpConfigValues? fromJson(Object? json) {
    if (json is! Map) return null;
    final enabled = json['enabled'];
    // Missing or non-boolean means "not reported", never a guessed false.
    if (enabled is! bool) return null;
    return EaVirtualSlTpConfigValues(enabled: enabled);
  }
}

/// Mirrors the `symbolBreakevenDefaults` group of an EA_CONFIG broadcast: the
/// three terms of Symbol Breakeven Auto-Close's trigger buffer
/// (BasketManager.mqh's ComputeSymbolCloseBuffer, `max(flatFloor, spreadCost,
/// pctCost)`).
///
/// These exist so the app can show what a symbol has to clear BEFORE it is
/// armed. Until this group existed the figure appeared only after arming, as
/// BASKET_STATUS's live buffer -- and [pctOfPrice] is the term that matters: at
/// its 0.001 default the buffer is 0.10% of the symbol's notional, which on any
/// sizeable basket dwarfs the [flatFloor] a trader would assume applies.
///
/// No effective/seed split, unlike every other group here: all three are
/// compile/restart EA inputs with no SET_EA_CONFIG path, so there is no
/// override for a seed to differ from.
class EaSymbolBreakevenDefaults {
  const EaSymbolBreakevenDefaults({
    required this.flatFloor,
    required this.spreadMult,
    required this.pctOfPrice,
  });

  /// Account-currency floor the buffer never falls below.
  final double flatFloor;

  /// Multiplier on the live cost of crossing the spread across every leg.
  final double spreadMult;

  /// Fraction of each leg's own entry price -- 0.001 is 0.10%.
  final double pctOfPrice;

  static EaSymbolBreakevenDefaults? fromJson(Object? json) {
    if (json is! Map) return null;
    final flatFloor = (json['flatFloor'] as num?)?.toDouble();
    final spreadMult = (json['spreadMult'] as num?)?.toDouble();
    final pctOfPrice = (json['pctOfPrice'] as num?)?.toDouble();
    // All three are needed to reproduce the EA's max(); a partial group would
    // let the app show a confidently wrong number, which is worse than showing
    // none. Missing means "this EA build doesn't report them".
    if (flatFloor == null || spreadMult == null || pctOfPrice == null) return null;
    return EaSymbolBreakevenDefaults(
      flatFloor: flatFloor,
      spreadMult: spreadMult,
      pctOfPrice: pctOfPrice,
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
    this.basketScopeEffective,
    this.basketScopeSeed,
    this.basketScopeSettable = const [],
    this.globalBreakevenEffective,
    this.globalBreakevenSeed,
    this.globalBreakevenSettable = const [],
    this.globalBreakevenBounds = const {},
    this.globalBreakevenTrailEffective,
    this.globalBreakevenTrailSeed,
    this.globalBreakevenTrailSettable = const [],
    this.globalBreakevenTrailBounds = const {},
    this.manualRiskGuardEffective,
    this.manualRiskGuardSeed,
    this.manualRiskGuardSettable = const [],
    this.manualRiskGuardBounds = const {},
    this.manualTpGuardEffective,
    this.manualTpGuardSeed,
    this.manualTpGuardSettable = const [],
    this.manualTpGuardBounds = const {},
    this.reversalGuardEffective,
    this.reversalGuardSeed,
    this.reversalGuardSettable = const [],
    this.reversalGuardBounds = const {},
    this.virtualSlTpEffective,
    this.virtualSlTpSeed,
    this.virtualSlTpSettable = const [],
    this.symbolBreakevenDefaults,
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

  /// The Basket Command Scope's runtime state. Null when the EA build predates
  /// it -- such a build has no scope to widen, so it behaves as both-false, but
  /// the UI shows the section as unavailable rather than offering switches the
  /// EA would silently ignore.
  ///
  /// No `bounds` companion: both fields are bools, and the EA deliberately
  /// sends an empty bounds map for them (a {min:0,max:1} would have the UI
  /// render a slider for a switch).
  final EaBasketScopeConfigValues? basketScopeEffective;
  final EaBasketScopeConfigValues? basketScopeSeed;
  final List<String> basketScopeSettable;

  bool isBasketScopeSettable(String key) => basketScopeSettable.contains(key);

  /// Global Basket Breakeven's threshold. Null on an EA build that predates
  /// the group, in which case the threshold exists but is only visible in the
  /// EA's own Inputs dialog.
  final EaGlobalBreakevenConfigValues? globalBreakevenEffective;
  final EaGlobalBreakevenConfigValues? globalBreakevenSeed;
  final List<String> globalBreakevenSettable;
  final Map<String, EaConfigBound> globalBreakevenBounds;

  bool isGlobalBreakevenSettable(String key) => globalBreakevenSettable.contains(key);

  /// Trail Past Breakeven's runtime state. Null on an EA build older than
  /// 3.90 -- the Settings card then says the EA needs updating, while the
  /// Dashboard's quick toggle keeps working through SET_GLOBAL_BREAKEVEN_TRAIL.
  final EaGlobalBreakevenTrailConfigValues? globalBreakevenTrailEffective;
  final EaGlobalBreakevenTrailConfigValues? globalBreakevenTrailSeed;
  final List<String> globalBreakevenTrailSettable;
  final Map<String, EaConfigBound> globalBreakevenTrailBounds;

  bool isGlobalBreakevenTrailSettable(String key) => globalBreakevenTrailSettable.contains(key);

  /// Manual Risk Guard's runtime state. Null on an EA build that predates the
  /// feature -- the Settings card then says the EA needs updating rather than
  /// showing a confident "off".
  final EaManualRiskGuardConfigValues? manualRiskGuardEffective;
  final EaManualRiskGuardConfigValues? manualRiskGuardSeed;
  final List<String> manualRiskGuardSettable;
  final Map<String, EaConfigBound> manualRiskGuardBounds;

  bool isManualRiskGuardSettable(String key) => manualRiskGuardSettable.contains(key);

  /// Manual TP Guard's runtime state. Null on an EA build that predates the
  /// feature -- same "EA needs updating" reading as the risk guard.
  final EaManualTpGuardConfigValues? manualTpGuardEffective;
  final EaManualTpGuardConfigValues? manualTpGuardSeed;
  final List<String> manualTpGuardSettable;
  final Map<String, EaConfigBound> manualTpGuardBounds;

  bool isManualTpGuardSettable(String key) => manualTpGuardSettable.contains(key);

  /// Close on Reversal's runtime state. Null on an EA build older than 4.23.
  final EaReversalGuardConfigValues? reversalGuardEffective;
  final EaReversalGuardConfigValues? reversalGuardSeed;
  final List<String> reversalGuardSettable;
  final Map<String, EaConfigBound> reversalGuardBounds;

  bool isReversalGuardSettable(String key) => reversalGuardSettable.contains(key);

  /// Null against an EA build older than Virtual SL/TP: not reported, which
  /// the app must not read as "off".
  final EaVirtualSlTpConfigValues? virtualSlTpEffective;
  final EaVirtualSlTpConfigValues? virtualSlTpSeed;
  final List<String> virtualSlTpSettable;

  bool isVirtualSlTpSettable(String key) => virtualSlTpSettable.contains(key);

  /// Symbol Breakeven Auto-Close's buffer terms. Null on an EA build that
  /// predates the group, in which case the app must show no figure at all
  /// rather than assume the compiled defaults -- see
  /// [EaSymbolBreakevenDefaults].
  final EaSymbolBreakevenDefaults? symbolBreakevenDefaults;

  /// How many rescues are running, so the UI can say what a change won't affect.
  final int activeRescues;

  /// True: overrides are persisted EA-side to disk and restored
  /// automatically on a restart or recompile, rather than reverting to the
  /// Inputs dialog. Carried explicitly so the UI states the EA's fact --
  /// an EA build older than persistence still reports false here.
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

    final basketScope = json['basketScope'];
    EaBasketScopeConfigValues? basketScopeEffective;
    EaBasketScopeConfigValues? basketScopeSeed;
    var basketScopeSettable = const <String>[];
    if (basketScope is Map) {
      basketScopeEffective = EaBasketScopeConfigValues.fromJson(basketScope['effective']);
      basketScopeSeed = EaBasketScopeConfigValues.fromJson(basketScope['seed']);
      basketScopeSettable =
          (basketScope['settable'] as List?)?.map((e) => e.toString()).toList() ?? const [];
      // No bounds parsed: the EA sends an empty map for this group on purpose.
    }

    final globalBreakeven = json['globalBreakeven'];
    EaGlobalBreakevenConfigValues? globalBreakevenEffective;
    EaGlobalBreakevenConfigValues? globalBreakevenSeed;
    var globalBreakevenSettable = const <String>[];
    var globalBreakevenBounds = const <String, EaConfigBound>{};
    if (globalBreakeven is Map) {
      globalBreakevenEffective = EaGlobalBreakevenConfigValues.fromJson(globalBreakeven['effective']);
      globalBreakevenSeed = EaGlobalBreakevenConfigValues.fromJson(globalBreakeven['seed']);
      globalBreakevenSettable =
          (globalBreakeven['settable'] as List?)?.map((e) => e.toString()).toList() ?? const [];
      final rawGlobalBreakevenBounds = globalBreakeven['bounds'];
      if (rawGlobalBreakevenBounds is Map) {
        final parsed = <String, EaConfigBound>{};
        rawGlobalBreakevenBounds.forEach((key, value) {
          final bound = EaConfigBound.fromJson(value);
          if (bound != null) parsed[key.toString()] = bound;
        });
        globalBreakevenBounds = parsed;
      }
    }

    final globalBreakevenTrail = json['globalBreakevenTrail'];
    EaGlobalBreakevenTrailConfigValues? globalBreakevenTrailEffective;
    EaGlobalBreakevenTrailConfigValues? globalBreakevenTrailSeed;
    var globalBreakevenTrailSettable = const <String>[];
    var globalBreakevenTrailBounds = const <String, EaConfigBound>{};
    if (globalBreakevenTrail is Map) {
      globalBreakevenTrailEffective = EaGlobalBreakevenTrailConfigValues.fromJson(globalBreakevenTrail['effective']);
      globalBreakevenTrailSeed = EaGlobalBreakevenTrailConfigValues.fromJson(globalBreakevenTrail['seed']);
      globalBreakevenTrailSettable =
          (globalBreakevenTrail['settable'] as List?)?.map((e) => e.toString()).toList() ?? const [];
      final rawGlobalBreakevenTrailBounds = globalBreakevenTrail['bounds'];
      if (rawGlobalBreakevenTrailBounds is Map) {
        final parsed = <String, EaConfigBound>{};
        rawGlobalBreakevenTrailBounds.forEach((key, value) {
          final bound = EaConfigBound.fromJson(value);
          if (bound != null) parsed[key.toString()] = bound;
        });
        globalBreakevenTrailBounds = parsed;
      }
    }

    final manualRiskGuard = json['manualRiskGuard'];
    EaManualRiskGuardConfigValues? manualRiskGuardEffective;
    EaManualRiskGuardConfigValues? manualRiskGuardSeed;
    var manualRiskGuardSettable = const <String>[];
    var manualRiskGuardBounds = const <String, EaConfigBound>{};
    if (manualRiskGuard is Map) {
      manualRiskGuardEffective = EaManualRiskGuardConfigValues.fromJson(manualRiskGuard['effective']);
      manualRiskGuardSeed = EaManualRiskGuardConfigValues.fromJson(manualRiskGuard['seed']);
      manualRiskGuardSettable =
          (manualRiskGuard['settable'] as List?)?.map((e) => e.toString()).toList() ?? const [];
      final rawManualRiskGuardBounds = manualRiskGuard['bounds'];
      if (rawManualRiskGuardBounds is Map) {
        final parsed = <String, EaConfigBound>{};
        rawManualRiskGuardBounds.forEach((key, value) {
          final bound = EaConfigBound.fromJson(value);
          if (bound != null) parsed[key.toString()] = bound;
        });
        manualRiskGuardBounds = parsed;
      }
    }

    final manualTpGuard = json['manualTpGuard'];
    EaManualTpGuardConfigValues? manualTpGuardEffective;
    EaManualTpGuardConfigValues? manualTpGuardSeed;
    var manualTpGuardSettable = const <String>[];
    var manualTpGuardBounds = const <String, EaConfigBound>{};
    if (manualTpGuard is Map) {
      manualTpGuardEffective = EaManualTpGuardConfigValues.fromJson(manualTpGuard['effective']);
      manualTpGuardSeed = EaManualTpGuardConfigValues.fromJson(manualTpGuard['seed']);
      manualTpGuardSettable =
          (manualTpGuard['settable'] as List?)?.map((e) => e.toString()).toList() ?? const [];
      final rawManualTpGuardBounds = manualTpGuard['bounds'];
      if (rawManualTpGuardBounds is Map) {
        final parsed = <String, EaConfigBound>{};
        rawManualTpGuardBounds.forEach((key, value) {
          final bound = EaConfigBound.fromJson(value);
          if (bound != null) parsed[key.toString()] = bound;
        });
        manualTpGuardBounds = parsed;
      }
    }

    final reversalGuard = json['reversalGuard'];
    EaReversalGuardConfigValues? reversalGuardEffective;
    EaReversalGuardConfigValues? reversalGuardSeed;
    var reversalGuardSettable = const <String>[];
    var reversalGuardBounds = const <String, EaConfigBound>{};
    if (reversalGuard is Map) {
      reversalGuardEffective = EaReversalGuardConfigValues.fromJson(reversalGuard['effective']);
      reversalGuardSeed = EaReversalGuardConfigValues.fromJson(reversalGuard['seed']);
      reversalGuardSettable =
          (reversalGuard['settable'] as List?)?.map((e) => e.toString()).toList() ?? const [];
      final rawBounds = reversalGuard['bounds'];
      if (rawBounds is Map) {
        final parsed = <String, EaConfigBound>{};
        rawBounds.forEach((key, value) {
          final bound = EaConfigBound.fromJson(value);
          if (bound != null) parsed[key.toString()] = bound;
        });
        reversalGuardBounds = parsed;
      }
    }

    final virtualSlTp = json['virtualSlTp'];
    EaVirtualSlTpConfigValues? virtualSlTpEffective;
    EaVirtualSlTpConfigValues? virtualSlTpSeed;
    var virtualSlTpSettable = const <String>[];
    if (virtualSlTp is Map) {
      virtualSlTpEffective = EaVirtualSlTpConfigValues.fromJson(virtualSlTp['effective']);
      virtualSlTpSeed = EaVirtualSlTpConfigValues.fromJson(virtualSlTp['seed']);
      virtualSlTpSettable =
          (virtualSlTp['settable'] as List?)?.map((e) => e.toString()).toList() ?? const [];
    }

    final symbolBreakevenDefaultsGroup = json['symbolBreakevenDefaults'];
    EaSymbolBreakevenDefaults? symbolBreakevenDefaults;
    if (symbolBreakevenDefaultsGroup is Map) {
      // `values`, not `effective`: nothing here is settable, so there is no
      // seed to compare against. No bounds/settable parsed for the same reason
      // -- the EA sends them empty on purpose.
      symbolBreakevenDefaults = EaSymbolBreakevenDefaults.fromJson(symbolBreakevenDefaultsGroup['values']);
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
      basketScopeEffective: basketScopeEffective,
      basketScopeSeed: basketScopeSeed,
      basketScopeSettable: basketScopeSettable,
      globalBreakevenEffective: globalBreakevenEffective,
      globalBreakevenSeed: globalBreakevenSeed,
      globalBreakevenSettable: globalBreakevenSettable,
      globalBreakevenBounds: globalBreakevenBounds,
      globalBreakevenTrailEffective: globalBreakevenTrailEffective,
      globalBreakevenTrailSeed: globalBreakevenTrailSeed,
      globalBreakevenTrailSettable: globalBreakevenTrailSettable,
      globalBreakevenTrailBounds: globalBreakevenTrailBounds,
      manualRiskGuardEffective: manualRiskGuardEffective,
      manualRiskGuardSeed: manualRiskGuardSeed,
      manualRiskGuardSettable: manualRiskGuardSettable,
      manualRiskGuardBounds: manualRiskGuardBounds,
      manualTpGuardEffective: manualTpGuardEffective,
      manualTpGuardSeed: manualTpGuardSeed,
      manualTpGuardSettable: manualTpGuardSettable,
      manualTpGuardBounds: manualTpGuardBounds,
      reversalGuardEffective: reversalGuardEffective,
      reversalGuardSeed: reversalGuardSeed,
      reversalGuardSettable: reversalGuardSettable,
      reversalGuardBounds: reversalGuardBounds,
      virtualSlTpEffective: virtualSlTpEffective,
      virtualSlTpSeed: virtualSlTpSeed,
      virtualSlTpSettable: virtualSlTpSettable,
      symbolBreakevenDefaults: symbolBreakevenDefaults,
    );
  }
}
