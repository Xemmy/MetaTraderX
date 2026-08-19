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

/// Arm-time preview of [symbolCloseBuffer]: what a symbol would have to clear
/// if it were armed right now.
///
/// Every input is nullable and a missing one returns **null, meaning "show no
/// figure"** -- deliberately unlike [symbolCloseBuffer] itself, which falls
/// back to [flatFloor]. That fallback is right inside the EA, where flatFloor
/// is a real configured value; here it would print the SMALLEST of the three
/// terms as though it were the threshold, which is the precise mistake this
/// preview exists to correct. A trader reading "$2.00" for a buffer that is
/// really $106.50 is worse off than one reading nothing.
///
/// [legs] must carry real volume: with none the EA's formula collapses to
/// flatFloor for the same reason, so an all-unusable leg list returns null too.
double? symbolCloseBufferPreview({
  required double? spread,
  required double? tickValue,
  required double? tickSize,
  required List<SymbolLegSnapshot> legs,
  required double? flatFloor,
  required double? spreadMult,
  required double? pctOfPrice,
}) {
  if (flatFloor == null || spreadMult == null || pctOfPrice == null) return null;
  if (tickValue == null || tickSize == null || tickValue <= 0 || tickSize <= 0) return null;
  if (spread == null || spread < 0 || !spread.isFinite) return null;

  var usableVolume = 0.0;
  for (final leg in legs) {
    if (leg.volume > 0 && leg.openPrice.isFinite) usableVolume += leg.volume;
  }
  if (usableVolume <= 0) return null;

  return symbolCloseBuffer(
    spread: spread,
    tickValue: tickValue,
    tickSize: tickSize,
    legs: legs,
    flatFloor: flatFloor,
    spreadMult: spreadMult,
    pctOfPrice: pctOfPrice,
  );
}

/// Whether the app asked for a symbol to be armed and the EA is not running
/// it -- worth telling the trader about, because both causes are invisible
/// otherwise.
///
/// The EA holds its arm table in RAM with no persistence, so a terminal
/// restart, a recompile or a reattach disarms every symbol; a full table
/// (100 symbols) rejects a fresh arm with nothing but an Experts-log line.
/// Either way the app's request simply stops being reflected.
///
/// [hasOpenPositions] is the discriminator that keeps the NORMAL path quiet.
/// The rule is one-shot: when it fires it closes every position on the symbol
/// and drops the slot, so a fired rule leaves nothing open. Positions still
/// sitting there with no arm means the arm was lost, not spent.
bool symbolBreakevenArmLost({
  required bool intendedArmed,
  required bool eaReportsArmed,
  required bool hasOpenPositions,
}) =>
    intendedArmed && !eaReportsArmed && hasOpenPositions;

/// Drops symbols from the app's intent set once there is nothing left to say
/// about them -- the EA is not arming them AND they have no open positions.
///
/// That combination is the one-shot rule having fired (or the trader having
/// closed the symbol by hand). Leaving the entry behind would make the NEXT
/// trade on that symbol open under a stale "you armed this" warning for an arm
/// the trader made in a previous, already-finished basket.
Set<String> pruneSymbolBreakevenIntent({
  required Set<String> intent,
  required Set<String> eaArmedSymbols,
  required Set<String> symbolsWithPositions,
}) {
  if (intent.isEmpty) return intent;
  final kept = intent
      .where((symbol) => eaArmedSymbols.contains(symbol) || symbolsWithPositions.contains(symbol))
      .toSet();
  // Identity is preserved when nothing changed, so a caller can skip a
  // needless state rebuild on every BASKET_STATUS frame.
  return kept.length == intent.length ? intent : kept;
}
