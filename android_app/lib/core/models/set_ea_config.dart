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

import 'ea_config.dart' show ManualTpMode, ReversalTimeframe;
import 'set_global_breakeven_trail.dart' show BreakevenTrailCoverage;

class SetEaConfigPayload {
  const SetEaConfigPayload({
    this.requestId,
    this.maxDrawdownPercent,
    this.preferHedgeOnTrip,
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
    this.gridBreakevenEnabled,
    this.gridBreakevenTriggerPoints,
    this.gridBreakevenTriggerMoney,
    this.basketScopeIncludeManual,
    this.basketScopeIncludeForeign,
    this.globalBreakevenThresholdMoney,
    this.globalBreakevenTrailEnabled,
    this.globalBreakevenTrailStepPips,
    this.globalBreakevenTrailDistancePips,
    this.globalBreakevenTrailCoverage,
    this.manualRiskGuardEnabled,
    this.manualRiskGuardPercent,
    this.manualRiskGuardVirtual,
    this.manualTpGuardEnabled,
    this.manualTpGuardMode,
    this.manualTpGuardPips,
    this.manualTpGuardMoney,
    this.manualTpGuardVirtual,
    this.reversalGuardEnabled,
    this.reversalGuardArmMoney,
    this.reversalGuardGivebackPercent,
    this.reversalGuardLockMoney,
    this.reversalGuardCandleSignal,
    this.reversalGuardTimeframe,
    this.reversalGuardMinBodyPoints,
    this.virtualSlTpEnabled,
  });

  /// Echoed back on the answering EA_CONFIG, so a pending write settles on
  /// its own confirmation rather than on any later frame.
  final String? requestId;

  /// Equity kill-switch ceiling, percent below the best closed balance (EA
  /// 4.48+; open profit never counts). Applies live to the
  /// NEXT trip -- not itself an action, so unlike every `rescue` field below
  /// there is no arm-time snapshot to reason about.
  final double? maxDrawdownPercent;

  /// Whether a trip freezes each owned position with an opposite-side hedge
  /// instead of closing it outright. Same live-applies-to-next-trip stance
  /// as [maxDrawdownPercent].
  final bool? preferHedgeOnTrip;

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

  /// Grid Breakeven Lock master switch. Grid legs only -- see
  /// [EaGridBreakevenConfigValues].
  final bool? gridBreakevenEnabled;

  /// Per-leg profit in points / account currency that moves a grid leg to its
  /// own breakeven. 0 is a meaningful value here -- it turns that trigger off
  /// -- so these are only omitted when null, never when zero.
  final double? gridBreakevenTriggerPoints;
  final double? gridBreakevenTriggerMoney;

  /// Whether basket commands may act on hand-opened positions (magic 0), and
  /// on another EA's positions. See [EaBasketScopeConfigValues].
  ///
  /// The EA refuses `includeForeign` unless `includeManual` is on as well, so
  /// turning the wider one on means sending both.
  final bool? basketScopeIncludeManual;
  final bool? basketScopeIncludeForeign;

  /// Global Basket Breakeven's arming threshold in account currency. Must be
  /// > 0 -- unlike the grid triggers, 0 is not "off" here, it would arm the
  /// sweep permanently, and the schema rejects it.
  final double? globalBreakevenThresholdMoney;

  /// Trail Past Breakeven's switch. Same EA state the Dashboard's quick
  /// toggle (SET_GLOBAL_BREAKEVEN_TRAIL) writes; this one is what the
  /// Settings card sends, confirmed by EA_CONFIG.
  final bool? globalBreakevenTrailEnabled;

  /// Minimum stop improvement, in pips, before the trail moves again. Schema
  /// bounds (0, 1000]; the EA re-clamps to [0.1, 1000].
  final double? globalBreakevenTrailStepPips;

  /// Extra pips between price and the trailed stop. 0 is meaningful -- the
  /// original tight trail -- so it is only omitted when null, never when zero.
  /// Schema bounds [0, 10000].
  final double? globalBreakevenTrailDistancePips;

  final BreakevenTrailCoverage? globalBreakevenTrailCoverage;

  /// Manual Risk Guard: automatic SL on hand-opened positions
  /// (mt5_ea/ManualRiskGuard.mqh). Turning it on sets stops on open positions
  /// straight away, so the Settings card confirms before sending true.
  final bool? manualRiskGuardEnabled;

  /// Risk per symbol + side, percent of balance. The schema bounds it to
  /// [0.01, 100] and the EA re-clamps regardless.
  final double? manualRiskGuardPercent;

  /// Hold this guard's stops inside the EA (virtual) instead of at the broker,
  /// even with the Virtual SL/TP master switch off (`manualRiskGuard.virtual`).
  final bool? manualRiskGuardVirtual;

  /// Manual TP Guard: automatic TP on hand-opened positions
  /// (mt5_ea/ManualTpGuard.mqh). Like the risk guard, turning it on writes to
  /// open positions straight away, so the Settings card confirms first.
  final bool? manualTpGuardEnabled;

  /// Which of [manualTpGuardPips] / [manualTpGuardMoney] sets the TP.
  final ManualTpMode? manualTpGuardMode;

  /// Pips from the average entry; schema bounds [0.1, 10000], EA re-clamps.
  final double? manualTpGuardPips;

  /// Group profit, account currency; schema bounds [0.01, 1000000], EA re-clamps.
  final double? manualTpGuardMoney;

  /// Hold this guard's TPs inside the EA (virtual) instead of at the broker,
  /// even with the Virtual SL/TP master switch off (`manualTpGuard.virtual`).
  final bool? manualTpGuardVirtual;

  /// Close on Reversal (`reversalGuard`, mt5_ea/ReversalGuard.mqh) -- see
  /// [EaReversalGuardConfigValues] for what each field means. Enabling only
  /// starts watching; nothing closes until a group arms and then reverses.
  final bool? reversalGuardEnabled;
  final double? reversalGuardArmMoney;
  final double? reversalGuardGivebackPercent;
  final double? reversalGuardLockMoney;
  final bool? reversalGuardCandleSignal;
  final ReversalTimeframe? reversalGuardTimeframe;
  final double? reversalGuardMinBodyPoints;

  /// Virtual SL/TP master switch (`virtualSlTp.enabled`): whether NEW
  /// positions get their SL/TP held inside the EA instead of at the broker.
  /// Levels already held stay enforced either way -- turning it off never
  /// strips protection from an open trade.
  final bool? virtualSlTpEnabled;

  /// Whether this carries any change at all. The schema sets
  /// `minProperties: 1` on each of the `rescue`, `killSwitch`,
  /// `gridBreakeven`, `basketScope`, `globalBreakeven`, `globalBreakevenTrail`,
  /// `manualRiskGuard`, `manualTpGuard`, `reversalGuard` and `virtualSlTp` objects, so an update with none
  /// populated is refused rather than treated as a no-op read.
  bool get isEmpty =>
      _rescue().isEmpty &&
      _killSwitch().isEmpty &&
      _gridBreakeven().isEmpty &&
      _basketScope().isEmpty &&
      _globalBreakeven().isEmpty &&
      _globalBreakevenTrail().isEmpty &&
      _manualRiskGuard().isEmpty &&
      _manualTpGuard().isEmpty &&
      _reversalGuard().isEmpty &&
      _virtualSlTp().isEmpty;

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

  Map<String, Object?> _killSwitch() => {
        if (maxDrawdownPercent != null) 'maxDrawdownPercent': maxDrawdownPercent,
        if (preferHedgeOnTrip != null) 'preferHedgeOnTrip': preferHedgeOnTrip,
      };

  Map<String, Object?> _gridBreakeven() => {
        if (gridBreakevenEnabled != null) 'enabled': gridBreakevenEnabled,
        if (gridBreakevenTriggerPoints != null) 'triggerPoints': gridBreakevenTriggerPoints,
        if (gridBreakevenTriggerMoney != null) 'triggerMoney': gridBreakevenTriggerMoney,
      };

  Map<String, Object?> _basketScope() => {
        if (basketScopeIncludeManual != null) 'includeManual': basketScopeIncludeManual,
        if (basketScopeIncludeForeign != null) 'includeForeign': basketScopeIncludeForeign,
      };

  Map<String, Object?> _globalBreakeven() => {
        if (globalBreakevenThresholdMoney != null)
          'thresholdMoney': globalBreakevenThresholdMoney,
      };

  Map<String, Object?> _globalBreakevenTrail() => {
        if (globalBreakevenTrailEnabled != null) 'enabled': globalBreakevenTrailEnabled,
        if (globalBreakevenTrailStepPips != null) 'stepPips': globalBreakevenTrailStepPips,
        if (globalBreakevenTrailDistancePips != null) 'distancePips': globalBreakevenTrailDistancePips,
        if (globalBreakevenTrailCoverage != null) 'coverage': globalBreakevenTrailCoverage!.wireValue,
      };

  Map<String, Object?> _manualRiskGuard() => {
        if (manualRiskGuardEnabled != null) 'enabled': manualRiskGuardEnabled,
        if (manualRiskGuardPercent != null) 'riskPercent': manualRiskGuardPercent,
        if (manualRiskGuardVirtual != null) 'virtual': manualRiskGuardVirtual,
      };

  Map<String, Object?> _manualTpGuard() => {
        if (manualTpGuardEnabled != null) 'enabled': manualTpGuardEnabled,
        if (manualTpGuardMode != null) 'mode': manualTpGuardMode!.wireValue,
        if (manualTpGuardPips != null) 'pips': manualTpGuardPips,
        if (manualTpGuardMoney != null) 'money': manualTpGuardMoney,
        if (manualTpGuardVirtual != null) 'virtual': manualTpGuardVirtual,
      };

  Map<String, Object?> _reversalGuard() => {
        if (reversalGuardEnabled != null) 'enabled': reversalGuardEnabled,
        if (reversalGuardArmMoney != null) 'armMoney': reversalGuardArmMoney,
        if (reversalGuardGivebackPercent != null) 'givebackPercent': reversalGuardGivebackPercent,
        if (reversalGuardLockMoney != null) 'lockMoney': reversalGuardLockMoney,
        if (reversalGuardCandleSignal != null) 'candleSignal': reversalGuardCandleSignal,
        if (reversalGuardTimeframe != null) 'timeframe': reversalGuardTimeframe!.wireValue,
        if (reversalGuardMinBodyPoints != null) 'minBodyPoints': reversalGuardMinBodyPoints,
      };

  Map<String, Object?> _virtualSlTp() => {
        if (virtualSlTpEnabled != null) 'enabled': virtualSlTpEnabled,
      };

  Map<String, Object?> toJson() => {
        if (requestId != null) 'requestId': requestId,
        if (_rescue().isNotEmpty) 'rescue': _rescue(),
        if (_killSwitch().isNotEmpty) 'killSwitch': _killSwitch(),
        if (_gridBreakeven().isNotEmpty) 'gridBreakeven': _gridBreakeven(),
        if (_basketScope().isNotEmpty) 'basketScope': _basketScope(),
        if (_globalBreakeven().isNotEmpty) 'globalBreakeven': _globalBreakeven(),
        if (_globalBreakevenTrail().isNotEmpty) 'globalBreakevenTrail': _globalBreakevenTrail(),
        if (_manualRiskGuard().isNotEmpty) 'manualRiskGuard': _manualRiskGuard(),
        if (_manualTpGuard().isNotEmpty) 'manualTpGuard': _manualTpGuard(),
        if (_reversalGuard().isNotEmpty) 'reversalGuard': _reversalGuard(),
        if (_virtualSlTp().isNotEmpty) 'virtualSlTp': _virtualSlTp(),
      };

  /// Builds a virtualSlTp-only payload: its own Settings card and switch,
  /// same reasoning as [manualTpGuard].
  static SetEaConfigPayload virtualSlTp({
    String? requestId,
    required bool enabled,
  }) =>
      SetEaConfigPayload(
        requestId: requestId,
        virtualSlTpEnabled: enabled,
      );

  /// Builds a globalBreakevenTrail-only payload: the Trail Past Breakeven
  /// card's own draft, same reasoning as [manualTpGuard]. Unlike
  /// [globalBreakeven], the switch rides here -- the trail's on/off is part of
  /// what the EA persists for this group.
  static SetEaConfigPayload globalBreakevenTrail({
    String? requestId,
    bool? enabled,
    double? stepPips,
    double? distancePips,
    BreakevenTrailCoverage? coverage,
  }) =>
      SetEaConfigPayload(
        requestId: requestId,
        globalBreakevenTrailEnabled: enabled,
        globalBreakevenTrailStepPips: stepPips,
        globalBreakevenTrailDistancePips: distancePips,
        globalBreakevenTrailCoverage: coverage,
      );

  /// Builds a reversalGuard-only payload: the Close on Reversal card's own
  /// draft, same reasoning as [manualTpGuard].
  static SetEaConfigPayload reversalGuard({
    String? requestId,
    bool? enabled,
    double? armMoney,
    double? givebackPercent,
    double? lockMoney,
    bool? candleSignal,
    ReversalTimeframe? timeframe,
    double? minBodyPoints,
  }) =>
      SetEaConfigPayload(
        requestId: requestId,
        reversalGuardEnabled: enabled,
        reversalGuardArmMoney: armMoney,
        reversalGuardGivebackPercent: givebackPercent,
        reversalGuardLockMoney: lockMoney,
        reversalGuardCandleSignal: candleSignal,
        reversalGuardTimeframe: timeframe,
        reversalGuardMinBodyPoints: minBodyPoints,
      );

  /// Builds a manualTpGuard-only payload: its own Settings card, its own
  /// draft, same reasoning as [manualRiskGuard].
  static SetEaConfigPayload manualTpGuard({
    String? requestId,
    bool? enabled,
    ManualTpMode? mode,
    double? pips,
    double? money,
    bool? virtual,
  }) =>
      SetEaConfigPayload(
        requestId: requestId,
        manualTpGuardEnabled: enabled,
        manualTpGuardMode: mode,
        manualTpGuardPips: pips,
        manualTpGuardMoney: money,
        manualTpGuardVirtual: virtual,
      );

  /// Builds a manualRiskGuard-only payload: its own Settings card, its own
  /// draft, same reasoning as [killSwitch].
  static SetEaConfigPayload manualRiskGuard({
    String? requestId,
    bool? enabled,
    double? riskPercent,
    bool? virtual,
  }) =>
      SetEaConfigPayload(
        requestId: requestId,
        manualRiskGuardEnabled: enabled,
        manualRiskGuardPercent: riskPercent,
        manualRiskGuardVirtual: virtual,
      );

  /// Builds a basketScope-only payload, same reasoning as [killSwitch] and
  /// [gridBreakeven]: its own Settings section, its own draft.
  ///
  /// Turning [includeForeign] ON sends [includeManual] true alongside it
  /// whatever the caller passed, because the EA refuses the wider scope
  /// without the narrower one and would otherwise silently drop it. Turning it
  /// OFF is left exactly as asked -- narrowing never needs help.
  static SetEaConfigPayload basketScope({
    String? requestId,
    bool? includeManual,
    bool? includeForeign,
  }) =>
      SetEaConfigPayload(
        requestId: requestId,
        basketScopeIncludeManual: includeForeign == true ? true : includeManual,
        basketScopeIncludeForeign: includeForeign,
      );

  /// Builds a globalBreakeven-only payload. The on/off switch is NOT here --
  /// that is SET_GLOBAL_BREAKEVEN's job; this is only the money threshold.
  static SetEaConfigPayload globalBreakeven({
    String? requestId,
    double? thresholdMoney,
  }) =>
      SetEaConfigPayload(
        requestId: requestId,
        globalBreakevenThresholdMoney: thresholdMoney,
      );

  /// Builds a gridBreakeven-only payload, same reasoning as [killSwitch]:
  /// its own Settings section, its own draft, no overlap with rescue tuning.
  static SetEaConfigPayload gridBreakeven({
    String? requestId,
    bool? enabled,
    double? triggerPoints,
    double? triggerMoney,
  }) =>
      SetEaConfigPayload(
        requestId: requestId,
        gridBreakevenEnabled: enabled,
        gridBreakevenTriggerPoints: triggerPoints,
        gridBreakevenTriggerMoney: triggerMoney,
      );

  /// Builds a kill-switch-only payload -- the counterpart to [fromDraft],
  /// which is strictly rescue tuning. Kept separate rather than folded into
  /// one giant factory because the two groups are edited from different
  /// sections of the Settings screen with unrelated drafts.
  static SetEaConfigPayload killSwitch({
    String? requestId,
    double? maxDrawdownPercent,
    bool? preferHedgeOnTrip,
  }) =>
      SetEaConfigPayload(
        requestId: requestId,
        maxDrawdownPercent: maxDrawdownPercent,
        preferHedgeOnTrip: preferHedgeOnTrip,
      );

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
