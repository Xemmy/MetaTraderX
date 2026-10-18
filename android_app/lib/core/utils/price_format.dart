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

/// Decimals to show for a price when the symbol's real SYMBOL_DIGITS is
/// unknown: 2 at index/crypto/metal scale, 5 at FX scale. One cut-off for
/// every surface so the same price never prints with different precision.
int guessPriceDigits(double reference) => reference >= 50 ? 2 : 5;

/// [value] with at most [maxDecimals] decimals and trailing zeros dropped,
/// so 1.19350 reads as 1.1935 and 20.00 as 20 -- for prices and pip
/// distances shown in, or seeded into, editable fields.
String trimDecimals(double value, int maxDecimals) {
  final text = value.toStringAsFixed(maxDecimals).replaceFirst(RegExp(r'0+$'), '');
  return text.endsWith('.') ? text.substring(0, text.length - 1) : text;
}
