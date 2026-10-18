/// Formats [amount] in [currency] for display.
///
/// [currency] is an ISO 4217-ish code as the wire sends it (`USD`, `EUR`,
/// ...). Unknown/null codes fall back to the bare code as a suffix rather
/// than guessing a symbol, since guessing wrong (e.g. defaulting to `$` on a
/// EUR account) is exactly the bug this exists to avoid.
///
/// **Decimals.** Two, except for currencies with no minor unit -- yen has no
/// sen in practice, so `¥412.50` is not an amount that exists. Pass
/// [decimals] to override where a call site genuinely wants something else.
///
/// An earlier version dropped to whole numbers at 1000 and above, so a
/// $1,234.56 balance rendered as `$1235`. That silently lost the cents on
/// essentially every real account, which is not a rounding choice a trading
/// app gets to make on the trader's behalf. Grouping separators are what
/// that rule was reaching for, and they are done properly below instead.
String formatMoney(double amount, String? currency, {int? decimals}) {
  final code = currency?.trim().toUpperCase();
  final places = decimals ?? (_zeroDecimalCurrencies.contains(code) ? 0 : 2);
  final sign = amount < 0 ? '-' : '';
  final formatted = _group(amount.abs().toStringAsFixed(places));

  final symbol = _currencySymbols[code];
  if (symbol != null) return '$sign$symbol$formatted';
  final raw = currency?.trim();
  if (raw == null || raw.isEmpty) return '$sign$formatted';
  return '$sign$formatted $raw';
}

/// [formatMoney] with an explicit `+` on a gain, as P/L figures read
/// (`+$12.50`, `-$3.00`). Exactly zero gets no sign.
String formatSignedMoney(double amount, String? currency) =>
    '${amount > 0 ? '+' : ''}${formatMoney(amount, currency)}';

/// Inserts thousands separators into an already-rounded decimal string.
///
/// Hand-rolled because `intl` is not a dependency here and pulling it in for
/// one comma would be a poor trade. Locale-blind on purpose: this app shows
/// one grouping style everywhere rather than following the device locale,
/// which would make the same balance read differently on two phones.
String _group(String fixed) {
  final dot = fixed.indexOf('.');
  final whole = dot == -1 ? fixed : fixed.substring(0, dot);
  final rest = dot == -1 ? '' : fixed.substring(dot);
  final buffer = StringBuffer();
  for (var i = 0; i < whole.length; i++) {
    if (i > 0 && (whole.length - i) % 3 == 0) buffer.write(',');
    buffer.write(whole[i]);
  }
  return '$buffer$rest';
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

/// Currencies quoted without a minor unit. Only the ones this app's symbol
/// table knows are listed; an unrecognised code falls through to two
/// decimals, which is the safe default for the codes brokers actually
/// denominate accounts in.
const Set<String> _zeroDecimalCurrencies = {'JPY'};
