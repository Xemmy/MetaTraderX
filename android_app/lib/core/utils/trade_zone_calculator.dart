import 'dart:math' as math;

/// Pure maths behind the Zones form: the range quick fill, the default stop,
/// the Scalp Small / Mid / Big take profits, the wrong-side checks, and the
/// ladder preview. It mirrors mt5_ea/TradeZones.mqh, which is what actually
/// sizes and places the orders -- the EA re-checks everything against its own
/// live quote and refuses a ladder it cannot place whole, so this is a
/// preview, never the authority.
///
/// A BUY zone sits below the market: its near edge is `upper`, its far edge
/// `lower`. A SELL zone mirrors it. The stop goes strictly beyond the far
/// edge, the take profit beyond the near edge.

/// The reward multiples behind the Scalp Small / Mid / Big chips: how many
/// times the distance from the near edge to the stop (1R) the take profit sits.
const List<({String label, double multiple})> kZoneTpPresets = [
  (label: 'Scalp Small', multiple: 1.0),
  (label: 'Mid', multiple: 2.0),
  (label: 'Big', multiple: 3.0),
];

/// Percent-of-price distances offered as range quick-fill chips.
const List<double> kZoneQuickFillPercents = [0.5, 1.0, 2.0];

double _roundTo(double value, int digits) {
  final factor = math.pow(10, digits).toDouble();
  return (value * factor).roundToDouble() / factor;
}

double _floorTo(double value, int digits) {
  final factor = math.pow(10, digits).toDouble();
  // The epsilon keeps an exact grid value from being pushed down a whole
  // point by floating-point noise.
  return (value * factor + 1e-6).floorToDouble() / factor;
}

double _ceilTo(double value, int digits) {
  final factor = math.pow(10, digits).toDouble();
  return (value * factor - 1e-6).ceilToDouble() / factor;
}

/// A zone [percent]% away from the live price on the correct side -- below the
/// ask for a Buy, above the bid for a Sell -- with a width of half that
/// distance. The near edge is rounded away from the market so the zone is
/// never nearer than the chosen distance. Only pre-fills the fields.
({double lower, double upper}) quickFillRange({
  required bool isBuy,
  required double bid,
  required double ask,
  required double percent,
  required int digits,
}) {
  if (isBuy) {
    final distance = ask * percent / 100;
    final upper = _floorTo(ask - distance, digits);
    final lower = _floorTo(upper - distance / 2, digits);
    return (lower: lower, upper: upper);
  }
  final distance = bid * percent / 100;
  final lower = _ceilTo(bid + distance, digits);
  final upper = _ceilTo(lower + distance / 2, digits);
  return (lower: lower, upper: upper);
}

/// The stop pre-filled for a range: a quarter of the zone's width beyond the
/// far edge, rounded away from the zone.
double defaultStopLoss({required bool isBuy, required double lower, required double upper, required int digits}) {
  final width = upper - lower;
  return isBuy ? _floorTo(lower - width / 4, digits) : _ceilTo(upper + width / 4, digits);
}

/// The take profit [multiple] x the near-edge-to-stop distance beyond the near
/// edge. Null when the range or stop is unusable (nothing sensible to fill).
double? takeProfitForMultiple({
  required bool isBuy,
  required double lower,
  required double upper,
  required double stopLoss,
  required double multiple,
  required int digits,
}) {
  final near = isBuy ? upper : lower;
  final risk = (near - stopLoss).abs();
  if (risk <= 0 || multiple <= 0) return null;
  return _roundTo(isBuy ? near + multiple * risk : near - multiple * risk, digits);
}

/// A plain-language problem with the zone as entered, or null when it is fine.
/// Checks the range, the stop's side, the take profit's side and that the
/// market is outside the zone (a limit order cannot rest inside it). [bid] and
/// [ask] may be null when no quote is known: that check is then skipped, and
/// the bridge and EA make it against their own.
String? validateZone({
  required bool isBuy,
  required double? lower,
  required double? upper,
  required double? stopLoss,
  required double? takeProfit,
  double? bid,
  double? ask,
}) {
  if (lower == null || upper == null || lower <= 0 || upper <= 0) return 'Enter the zone range.';
  if (upper <= lower) return 'The top price must be above the bottom price.';
  if (stopLoss == null || stopLoss <= 0) return 'Enter a stop loss.';
  if (isBuy ? stopLoss >= lower : stopLoss <= upper) {
    return isBuy ? "A Buy zone's stop goes below ${_fmt(lower)}." : "A Sell zone's stop goes above ${_fmt(upper)}.";
  }
  if (takeProfit == null || takeProfit <= 0) return 'Enter a take profit.';
  if (isBuy ? takeProfit <= upper : takeProfit >= lower) {
    return isBuy ? "A Buy zone's take profit goes above ${_fmt(upper)}." : "A Sell zone's take profit goes below ${_fmt(lower)}.";
  }
  if (isBuy && ask != null && ask > 0 && ask <= upper) {
    return 'Price is already inside or below this Buy zone. Place it below the market.';
  }
  if (!isBuy && bid != null && bid > 0 && bid >= lower) {
    return 'Price is already inside or above this Sell zone. Place it above the market.';
  }
  return null;
}

String _fmt(double v) {
  final text = v.toStringAsFixed(6).replaceFirst(RegExp(r'0+$'), '');
  return text.endsWith('.') ? text.substring(0, text.length - 1) : text;
}

class ZoneLeg {
  const ZoneLeg({required this.price, required this.lots, required this.riskMoney});

  final double price;
  final double lots;

  /// Money lost if this leg alone hits the stop.
  final double riskMoney;
}

class ZoneLadderPlan {
  const ZoneLadderPlan({required this.legs, required this.totalRisk, required this.budget, this.issue});

  final List<ZoneLeg> legs;
  final double totalRisk;

  /// balance x risk% / 100.
  final double budget;

  /// Why the EA would refuse this ladder whole, or null. Never trimmed: the EA
  /// refuses rather than place something the trader did not preview.
  final String? issue;
}

/// The ladder the EA will place: [tranches] limits from the near edge down the
/// zone (`near -/+ k * width / n`), each risking an equal share of the budget
/// down to the shared stop, lots floored to the broker's step. A leg under the
/// minimum lot refuses the whole ladder.
ZoneLadderPlan planZoneLadder({
  required bool isBuy,
  required double lower,
  required double upper,
  required double stopLoss,
  required int tranches,
  required double balance,
  required double riskPercent,
  required double moneyPerPriceUnit,
  required double volumeStep,
  required double volumeMin,
  required double volumeMax,
  double lotCap = 0,
  required int digits,
}) {
  final budget = balance * riskPercent / 100;
  if (tranches < 1 || upper <= lower || moneyPerPriceUnit <= 0 || budget <= 0) {
    return ZoneLadderPlan(legs: const [], totalRisk: 0, budget: math.max(0, budget), issue: 'Not enough information to size the ladder yet.');
  }
  final step = volumeStep > 0 ? volumeStep : 0.01;
  final width = upper - lower;
  final legs = <ZoneLeg>[];
  String? issue;
  var total = 0.0;
  for (var k = 0; k < tranches; k++) {
    final price = _roundTo(isBuy ? upper - k * width / tranches : lower + k * width / tranches, digits);
    final distance = isBuy ? price - stopLoss : stopLoss - price;
    if (distance <= 0) {
      issue = 'The stop is on the wrong side of leg ${k + 1}.';
      continue;
    }
    var lots = (budget / tranches) / (distance * moneyPerPriceUnit);
    if (lotCap > 0) lots = math.min(lots, lotCap);
    // MathFloor to the broker's step, exactly as the EA's NormalizeVolume.
    lots = (lots / step + 1e-8).floorToDouble() * step;
    if (volumeMax > 0) lots = math.min(lots, volumeMax);
    lots = _roundTo(lots, 8);
    if (lots < volumeMin - 1e-12) {
      issue ??= 'Leg ${k + 1} is below the broker minimum lot at this risk. Raise the risk or use fewer legs.';
      legs.add(ZoneLeg(price: price, lots: 0, riskMoney: 0));
      continue;
    }
    final risk = lots * distance * moneyPerPriceUnit;
    total += risk;
    legs.add(ZoneLeg(price: price, lots: lots, riskMoney: risk));
  }
  return ZoneLadderPlan(legs: legs, totalRisk: total, budget: budget, issue: issue);
}
