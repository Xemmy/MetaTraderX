/// Formats a price distance in a symbol's own quote currency.
///
/// Decimals are picked from magnitude rather than from the symbol's real
/// SYMBOL_DIGITS, which the app never receives. Two decimals on a BTC-scale
/// number and five on an FX-scale one is right in both cases; a fixed choice
/// would be wrong in one of them.
///
/// Lives here rather than in a screen file because more than one surface now
/// prints a bare price distance -- the Rescue arm dialog's stop distance and
/// the per-pair average entry panel's distance-to-breakeven.
library;

String formatQuoteDistance(double distance) {
  final magnitude = distance.abs();
  if (magnitude >= 100) return distance.toStringAsFixed(2);
  if (magnitude >= 1) return distance.toStringAsFixed(3);
  return distance.toStringAsFixed(5);
}
