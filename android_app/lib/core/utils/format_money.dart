/// Formats [amount] in [currency] for display. There is no money formatter
/// today (docs/TEXT_TO_TRADES_PLAN.md's "App -- currency formatting" note):
/// `$` is hardcoded across ~12 files and `intl` is not a dependency. This is
/// scoped to Text-to-Trades' new confirmation card only -- sweeping the
/// existing hardcoded call sites onto this is noted there as a follow-up,
/// not done here.
///
/// [currency] is an ISO 4217-ish code as the wire sends it (`USD`, `EUR`,
/// ...). Unknown/null codes fall back to the bare code as a prefix rather
/// than guessing a symbol, since guessing wrong (e.g. defaulting to `$` on a
/// EUR account) is exactly the bug this exists to avoid.
String formatMoney(double amount, String? currency) {
  final rounded = amount.abs();
  final formatted = rounded.toStringAsFixed(rounded < 1000 ? 2 : 0);
  final sign = amount < 0 ? '-' : '';
  final symbol = _currencySymbols[currency?.toUpperCase()];
  if (symbol != null) return '$sign$symbol$formatted';
  final code = currency?.trim();
  if (code == null || code.isEmpty) return '$sign$formatted';
  return '$sign$formatted $code';
}

const Map<String, String> _currencySymbols = {
  'USD': r'$',
  'EUR': '€',
  'GBP': '£',
  'JPY': '¥',
  'AUD': r'A$',
  'CAD': r'C$',
  'CHF': 'CHF ',
  'NZD': r'NZ$',
};
