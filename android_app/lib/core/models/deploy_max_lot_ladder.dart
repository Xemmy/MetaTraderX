import 'execute_order.dart';

/// Max Lot ladder risk size: lose the whole balance, or half of it, if every
/// order fills and the shared stop is hit.
enum MaxLotRisk {
  full(100),
  half(50);

  const MaxLotRisk(this.percent);

  /// The wire value of `riskPercent`.
  final int percent;
}

/// Matches vps_bridge's DEPLOY_MAX_LOT_LADDER schema
/// (src/schemas/deployMaxLotLadder.schema.ts). The app sizes the ladder
/// (max_lot_ladder_calculator.dart) and sends the exact prices; the EA
/// re-checks risk and margin against its live data and refuses the whole
/// ladder rather than over-risk.
class DeployMaxLotLadderPayload {
  const DeployMaxLotLadderPayload({
    required this.ladderId,
    required this.symbol,
    required this.direction,
    required this.slPrice,
    required this.risk,
    required this.lotPerLevel,
    required this.levels,
    required this.refPrice,
  });

  final String ladderId;
  final String symbol;
  final OrderSide direction;
  final double slPrice;
  final MaxLotRisk risk;
  final double lotPerLevel;

  /// Entry prices, nearest the market first; `levels[0]` is the market order.
  final List<double> levels;

  /// The quote the ladder was built from (ask for BUY, bid for SELL).
  final double refPrice;

  /// A Full ladder asks the bridge to waive its drawdown guard: the trader
  /// has chosen to put the whole balance at risk, which is exactly what that
  /// guard would otherwise refuse. The bridge honours it for Full only.
  String? get overrideGuard => risk == MaxLotRisk.full ? 'DRAWDOWN_LIMIT_EXCEEDED' : null;

  Map<String, Object?> toJson() => {
    'ladderId': ladderId,
    'symbol': symbol,
    'direction': direction.wireValue,
    'slPrice': slPrice,
    'riskPercent': risk.percent,
    'lotPerLevel': lotPerLevel,
    'levels': levels,
    'refPrice': refPrice,
    if (overrideGuard != null) 'overrideGuard': overrideGuard,
  };
}
