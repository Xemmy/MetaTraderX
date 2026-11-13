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

/// Effectively "no upper limit". The EA accepts any finite value; the app
/// only enforces the sanity rules below (a number, not negative, a percent no
/// higher than 100, a ratio no higher than 1, a cycle count the EA can hold).
const double kNoUpperLimit = double.infinity;

/// Every settable field, in display order. Mirrors the `settable` array
/// SendEaConfig emits. Labels carry their unit in brackets so no value is ever
/// ambiguous (account currency vs price units vs percent vs count).
const kEaTuningFields = <EaTuningField>[
  EaTuningField(
    key: 'maxLossMoney',
    label: 'Close both trades if their combined loss reaches (account currency)',
    min: 0,
    max: kNoUpperLimit,
    scope: EaTuningScope.nextArmOnly,
    isInteger: false,
    helper: 'When a hedge rescue is losing this much money in total, the EA closes the original '
        'trade and its hedge. 0 = never close automatically, so you are the only stop. '
        'Only applies to rescues started after you change it.',
  ),
  EaTuningField(
    key: 'maxConcurrent',
    label: 'Most rescues running at once (count)',
    min: 1,
    max: kNoUpperLimit,
    scope: EaTuningScope.live,
    isInteger: true,
    helper: 'Only stops NEW rescues from starting. Ones already running are untouched.',
  ),
  EaTuningField(
    key: 'maxCyclesCeiling',
    label: 'Most profit-taking rounds per rescue (count, 1–20)',
    min: 1,
    max: 20,
    scope: EaTuningScope.liveDownwardOnly,
    isInteger: true,
    helper: 'A round = the hedge makes a profit, the EA takes it, then opens a fresh hedge. '
        'Lowering this also lowers running rescues, which can only stop them hedging again. '
        'Raising it applies to new rescues only.',
  ),
  EaTuningField(
    key: 'maxHedgesCeiling',
    label: 'Most hedges opened per rescue (count)',
    min: 1,
    max: kNoUpperLimit,
    scope: EaTuningScope.live,
    isInteger: true,
    helper: 'A hedge that is stopped out at a loss uses up one of these.',
  ),
  EaTuningField(
    key: 'defaultHedgeRatio',
    label: 'Hedge size compared with your trade (0.01–1, 1 = same lots)',
    min: 0.0001,
    max: 1.0,
    scope: EaTuningScope.nextArmOnly,
    isInteger: false,
    helper: '1 opens a hedge the same size as your losing trade (freezes the loss). 0.5 opens half '
        'the size. Cannot go above 1 so a hedge never outweighs the trade it protects.',
  ),
  EaTuningField(
    key: 'defaultHedgeSlDistance',
    label: 'Last resort stop distance for a hedge (price units, not pips)',
    min: 0.0001,
    max: kNoUpperLimit,
    scope: EaTuningScope.nextArmOnly,
    isInteger: false,
    helper: 'Rarely used. The EA normally places the hedge stop from the symbol\'s own volatility (ATR); '
        'if ATR is not ready it uses a percentage of price. This flat distance is only used if both '
        'cannot be worked out, so changing it usually has no visible effect.',
  ),
  EaTuningField(
    key: 'rehedgeUsd',
    label: 'Open another hedge after price moves against you by (price units, not pips)',
    min: 0.0001,
    max: kNoUpperLimit,
    scope: EaTuningScope.nextArmOnly,
    isInteger: false,
    helper: 'Measured in the symbol\'s own price, e.g. 7.5 on gold means the price moved 7.50. '
        'Only applies to rescues started after you change it.',
  ),
  EaTuningField(
    key: 'defaultHarvest',
    label: 'Hedge profit at which the EA starts protecting it (account currency)',
    min: 0,
    max: kNoUpperLimit,
    scope: EaTuningScope.nextArmOnly,
    isInteger: false,
    helper: 'Not a take-profit: reaching it only switches on the "give back" rule below. '
        '0 = rely on the trailing rule alone.',
  ),
  EaTuningField(
    key: 'defaultHarvestGiveBackPct',
    label: 'Close the hedge after it gives back this share of its best profit (%)',
    min: 0,
    max: 100,
    scope: EaTuningScope.nextArmOnly,
    isInteger: false,
    helper: 'Example: best profit was \$20 and this is 35% -> the hedge closes if profit falls '
        'to \$13. Never closes below the profit level above.',
  ),
  EaTuningField(
    key: 'defaultDeleverageReinvestPct',
    label: 'Share of banked hedge profit used to shrink your losing trade (%)',
    min: 0,
    max: 100,
    scope: EaTuningScope.nextArmOnly,
    isInteger: false,
    helper: 'The rest is kept as profit. Only used when "Use hedge profit to shrink the losing '
        'trade" is on.',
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
  if (field == null || !field.isInteger) return value.toStringAsFixed(2);
  return value.round().toString();
}
