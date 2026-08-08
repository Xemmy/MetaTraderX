/// Pure mirror of the `kRescue*` clamp bounds and the apply-scope rules in
/// mt5_ea/RescueHedge.mqh.
///
/// MQL5 has no unit-test harness in this repo, so the arithmetic that decides
/// whether a tuning value is safe is ported here and tested here, with the
/// MQL5 kept as its mirror. Same arrangement as rescue_calculator.dart <->
/// RescueHedge.mqh and grid_calculator.dart <-> StrategyXGrid.mqh. When one
/// side changes, both must -- the tests in test/ea_config_clamps_test.dart
/// are what catch the drift.
///
/// These bounds are the FALLBACK. The live EA sends its own bounds on every
/// EA_CONFIG, and the UI validates against those in preference, so a
/// mismatch between an older app and a newer EA cannot silently apply the
/// wrong limit. This copy is what the UI uses before the first frame
/// arrives, and what the tests pin.
library;

/// Whether a change to a field reaches rescues that are already running.
///
/// This is the visible half of the EA's governing invariant: *a live tuning
/// change may only ever REFUSE a future action, never CLOSE or OPEN a
/// position.* Anything that could close or open one is snapshotted at ARM
/// instead, and the UI has to say which is which -- guessing here costs
/// money.
enum EaTuningScope {
  /// Takes effect on running rescues immediately. Only ever refuses a future
  /// arm or a future hedge submit.
  live,

  /// Only ever lowers a running rescue's budget, never raises it.
  liveDownwardOnly,

  /// Snapshotted into the slot at ARM: applies to rescues armed from now on.
  nextArmOnly,
}

class EaTuningField {
  const EaTuningField({
    required this.key,
    required this.label,
    required this.min,
    required this.max,
    required this.scope,
    required this.isInteger,
    this.helper,
  });

  /// Wire key, matching setEaConfig.schema.ts and EA_CONFIG's `settable`.
  final String key;
  final String label;
  final double min;
  final double max;
  final EaTuningScope scope;
  final bool isInteger;
  final String? helper;

  double clamp(double value) {
    final v = value < min ? min : (value > max ? max : value);
    return isInteger ? v.roundToDouble() : v;
  }

  bool isValid(double value) => value >= min && value <= max;
}

/// Every settable field, in display order. Mirrors the `settable` array
/// SendEaConfig emits and the `kRescue*` consts it clamps against.
const kEaTuningFields = <EaTuningField>[
  EaTuningField(
    key: 'maxLossMoney',
    label: 'Abort if combined loss reaches',
    min: 0,
    max: 1000000,
    scope: EaTuningScope.nextArmOnly,
    isInteger: false,
    helper: '0 disables the automatic abort entirely, leaving you as the only stop. '
        'Never applied to a rescue already running: tightening an abort closes both its legs.',
  ),
  EaTuningField(
    key: 'maxConcurrent',
    label: 'Rescues allowed at once',
    min: 1,
    max: 1000,
    scope: EaTuningScope.live,
    isInteger: true,
    helper: 'Only refuses NEW rescues. Ones already running are untouched.',
  ),
  EaTuningField(
    key: 'maxCyclesCeiling',
    label: 'Harvest cycles per rescue',
    min: 1,
    max: 20,
    scope: EaTuningScope.liveDownwardOnly,
    isInteger: true,
    helper: 'Lowering this also lowers running rescues, which can only stop them re-hedging. '
        'Raising it applies to new rescues only -- a running one keeps the budget you armed it with.',
  ),
  EaTuningField(
    key: 'maxHedgesCeiling',
    label: 'Hedges per rescue',
    min: 1,
    max: 50,
    scope: EaTuningScope.live,
    isInteger: true,
    helper: 'A hedge stopped out at a loss spends one of these but not a harvest cycle.',
  ),
  EaTuningField(
    key: 'defaultHedgeRatio',
    label: 'Hedge size vs the position',
    min: 0.01,
    max: 1.0,
    scope: EaTuningScope.nextArmOnly,
    isInteger: false,
    helper: '1.0 is a full freeze. Capped at 1.0 so a hedge can never exceed what it protects.',
  ),
  EaTuningField(
    key: 'defaultHedgeSlDistance',
    label: 'Hedge stop distance — last resort',
    min: 0.01,
    max: 10000,
    scope: EaTuningScope.nextArmOnly,
    isInteger: false,
    helper: 'NOT the usual stop distance, and rarely used at all. The EA derives the stop '
        'from the symbol\'s own ATR; when ATR is not ready it falls back to a percentage of '
        'price. This flat figure is reached only if price and spread are both unreadable, so '
        'changing it will usually have no visible effect.',
  ),
  EaTuningField(
    key: 'rehedgeUsd',
    label: 'Re-hedge after price moves against you by',
    min: 0.01,
    max: 100000,
    scope: EaTuningScope.nextArmOnly,
    isInteger: false,
    helper: 'A price distance in the symbol\'s own quote currency, not pips. '
        'Snapshotted when a rescue arms, so narrowing it can never open a hedge on a running one.',
  ),
  EaTuningField(
    key: 'defaultHarvest',
    label: 'Profit worth banking from a hedge',
    min: 0,
    max: 1000000,
    scope: EaTuningScope.nextArmOnly,
    isInteger: false,
    helper: 'A floor, not a take-profit: reaching it arms the give-back below '
        'rather than closing the hedge. 0 leaves the trail as the only timing.',
  ),
  EaTuningField(
    key: 'defaultHarvestGiveBackPct',
    label: 'Give-back that banks a hedge',
    min: 0,
    max: 100,
    scope: EaTuningScope.nextArmOnly,
    isInteger: false,
    helper: 'Percent of the hedge\'s best profit that, once handed back, banks '
        'it -- but never below the floor above. The trail still runs underneath.',
  ),
  EaTuningField(
    key: 'defaultDeleverageReinvestPct',
    label: 'Banked profit spent shrinking the position',
    min: 0,
    max: 95,
    scope: EaTuningScope.nextArmOnly,
    isInteger: false,
    helper: 'The rest is kept as realized profit. Only used when deleveraging '
        'is on for that rescue.',
  ),
];

EaTuningField? eaTuningFieldFor(String key) {
  for (final field in kEaTuningFields) {
    if (field.key == key) return field;
  }
  return null;
}

/// Formats a value the way the EA reports it, so the UI's "12.00 -> 25.00"
/// reads the same as the Experts log.
String formatEaTuningValue(String key, double value) {
  final field = eaTuningFieldFor(key);
  if (field == null) return value.toStringAsFixed(2);
  if (field.isInteger) return value.round().toString();
  return value.toStringAsFixed(key == 'defaultHedgeRatio' ? 2 : 2);
}
