/// Pure mirror of mt5_ea/BasketManager.mqh's ComputeSymbolCloseBuffer --
/// same arrangement as rescue_calculator.dart <-> RescueHedge.mqh and
/// grid_calculator.dart <-> StrategyXGrid.mqh: MQL5 has no test harness in
/// this repo, so the arithmetic is ported here and tested here, with the
/// MQL5 kept as its mirror.
///
/// IMPORTANT: this is NOT what the running app trusts for live status.
/// BASKET_STATUS reports the EA's own live-computed net/buffer directly
/// (see SymbolBreakevenCloseStatus) precisely because the buffer needs
/// spread/tickValue/tickSize for a symbol the app is not guaranteed to have
/// cached -- see that class's own doc comment. This mirror exists to (a)
/// prove the formula against known cases in a test suite MQL5 doesn't have,
/// and (b) power an optional arm-time preview when the app DOES have that
/// symbol's data cached.
library;

/// One leg's contribution to the buffer's volume-weighted terms.
class SymbolLegSnapshot {
  const SymbolLegSnapshot({required this.openPrice, required this.volume});

  final double openPrice;
  final double volume;
}

/// `max(flatFloor, spreadCost, pctCost)` -- see mt5_ea/README.md's Symbol
/// Breakeven Auto-Close section for why each of the three terms exists.
///
/// [spread] is a price distance (ask - bid), not the broker's integer
/// SYMBOL_SPREAD -- same reasoning as RescueFallbackHedgeSlDistance, which
/// reads live bid/ask rather than a reported integer some crypto/CFD
/// symbols leave stuck at 0.
///
/// Returns [flatFloor] -- never 0 -- when there is no volume on the symbol,
/// or when tickValue/tickSize can't produce a usable money-per-price ratio,
/// so a data gap can only ever make the buffer HARDER to clear, never
/// easier.
double symbolCloseBuffer({
  required double spread,
  required double tickValue,
  required double tickSize,
  required List<SymbolLegSnapshot> legs,
  required double flatFloor,
  required double spreadMult,
  required double pctOfPrice,
}) {
  final moneyPerPrice = (tickValue > 0 && tickSize > 0) ? tickValue / tickSize : 0.0;

  var totalVolume = 0.0;
  var volumeWeightedPrice = 0.0;
  for (final leg in legs) {
    if (leg.volume <= 0) continue;
    totalVolume += leg.volume;
    volumeWeightedPrice += leg.openPrice * leg.volume;
  }

  if (totalVolume <= 0 || moneyPerPrice <= 0) return flatFloor;

  final spreadCost = spread * moneyPerPrice * totalVolume * spreadMult;
  final pctCost = volumeWeightedPrice * pctOfPrice * moneyPerPrice;

  var buffer = flatFloor;
  if (spreadCost > buffer) buffer = spreadCost;
  if (pctCost > buffer) buffer = pctCost;
  return buffer;
}

/// Whether a symbol's live floating profit has cleared its buffer. Matches
/// the EA's own `net >= buffer` check in SymbolBreakevenCloseManager.Update.
bool symbolShouldClose({required double net, required double buffer}) => net >= buffer;
