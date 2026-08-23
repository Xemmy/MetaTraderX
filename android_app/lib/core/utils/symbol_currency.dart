/// Decomposes a trading symbol into the fiat currencies whose economic
/// calendar it is exposed to -- the News panel's filter
/// (docs/NEWS_FEED_PLAN.md's "Filtering location: on the app") uses this to
/// show only calendar rows/headlines relevant to what the trader actually
/// holds.
///
/// This is deliberately simple rather than a broker-symbol database: it
/// reads the first run of A-Z letters, capped at 6, off the front of
/// [rawSymbol] -- which lands on the real 6-letter pair code regardless of
/// any broker suffix appended after it (`XAUUSDm`, `EURUSD.a`, `GBPUSD_i`
/// all read as `XAUUSD`/`EURUSD`/`GBPUSD`, since the suffix starts with a
/// non-letter or comes after the 6th letter either way).
///
/// **The documented fallback, not a bug**: a symbol that does not resolve
/// to two recognised fiat codes -- an index (`GER40`, `US30`), a metal
/// (`XAUUSD`, no calendar publishes `XAU` events), or crypto (`BTCUSD`, no
/// macro calendar at all) -- is treated as USD-exposed rather than dropped.
/// Silently dropping it would hide an FOMC decision from a gold trader,
/// which is the exact failure this filter exists to prevent.
Set<String> currenciesForSymbol(String rawSymbol) {
  final code = _leadingLetters(rawSymbol, 6);
  if (code.length == 6) {
    final first = code.substring(0, 3);
    final last = code.substring(3, 6);
    if (_fiatCurrencies.contains(first) && _fiatCurrencies.contains(last)) {
      return {first, last};
    }
    // A non-fiat first leg (gold/silver/crypto) still prices mainly off the
    // second (quote) currency's data -- keep that leg rather than dropping
    // the symbol entirely.
    if (_nonFiatLeadingLegs.contains(first) && _fiatCurrencies.contains(last)) {
      return {last};
    }
  }
  return const {'USD'};
}

String _leadingLetters(String symbol, int max) {
  final buffer = StringBuffer();
  for (final unit in symbol.codeUnits) {
    final ch = String.fromCharCode(unit);
    if (RegExp(r'[A-Za-z]').hasMatch(ch)) {
      buffer.write(ch.toUpperCase());
      if (buffer.length >= max) break;
    } else {
      break;
    }
  }
  return buffer.toString();
}

/// Currencies an economic calendar actually publishes events for. Not
/// exhaustive of every ISO 4217 code -- just what a retail forex calendar
/// covers -- widen this list rather than the fallback if a held pair is
/// misfiring into the USD-only bucket.
const Set<String> _fiatCurrencies = {
  'USD', 'EUR', 'GBP', 'JPY', 'AUD', 'NZD', 'CAD', 'CHF',
  'CNH', 'CNY', 'SGD', 'HKD', 'ZAR', 'MXN', 'TRY', 'SEK',
  'NOK', 'DKK', 'PLN', 'HUF', 'CZK', 'ILS', 'THB', 'INR', 'KRW',
};

/// Metals and crypto tickers that lead a 6-letter symbol but have no
/// calendar of their own -- see currenciesForSymbol's doc comment.
const Set<String> _nonFiatLeadingLegs = {
  'XAU', 'XAG', 'XPT', 'XPD', // gold, silver, platinum, palladium
  'BTC', 'ETH', 'LTC', 'XRP', 'BCH', 'ADA', 'SOL', 'DOGE',
};
