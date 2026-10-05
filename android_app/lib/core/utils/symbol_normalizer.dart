/// Dart mirror of `normalizeSymbolId` in vps_bridge/src/utils/symbolMapper.ts.
///
/// The bridge canonicalizes every broker symbol it relays, and ALSO the symbol
/// a command asks for, before matching them. The app must canonicalize the
/// typed symbol the same way or its "exists on this broker" check disagrees
/// with the bridge (`US100.cash` vs a broker's `NAS100`/`USTEC`).
///
/// Keep the tables below in lock-step with symbolMapper.ts. Drift is guarded
/// by the shared vectors in vps_bridge/test/fixtures/symbol_normalize_vectors.json,
/// asserted by both vps_bridge/test/symbolMapper.test.ts and
/// android_app/test/symbol_normalizer_test.dart.
String normalizeSymbolId(String raw) {
  final upper = raw.trim().toUpperCase().replaceFirst(_leadingMarker, '');
  if (upper.isEmpty) return '';

  final delimiterStripped = _stripDelimitedSuffix(upper);
  final aliasedEarly = _nameAliases[delimiterStripped];
  if (aliasedEarly != null) return aliasedEarly;

  if (_isRecognizedRoot(delimiterStripped)) return delimiterStripped;

  final core = _stripUndelimitedSuffix(delimiterStripped);
  return _nameAliases[core] ?? core;
}

final RegExp _delimitedSuffix = RegExp(r'[._\-#][A-Z0-9]{0,6}$');
final RegExp _leadingMarker = RegExp(r'^[#._]+');
const int _maxUndelimitedSuffixLen = 5;

String _stripDelimitedSuffix(String upper) {
  final stripped = upper.replaceFirst(_delimitedSuffix, '');
  return stripped.length >= 3 ? stripped : upper;
}

String _stripUndelimitedSuffix(String upper) {
  for (var cut = 1; cut <= _maxUndelimitedSuffixLen && upper.length - cut >= 3; cut++) {
    final candidate = upper.substring(0, upper.length - cut);
    if (_isRecognizedRoot(candidate) || _nameAliases.containsKey(candidate)) return candidate;
  }
  return upper;
}

bool _isRecognizedRoot(String value) {
  if (_instrumentRoots.contains(value)) return true;
  return value.length == 6 &&
      _currencyCodes.contains(value.substring(0, 3)) &&
      _currencyCodes.contains(value.substring(3));
}

const Set<String> _currencyCodes = {
  'AUD', 'CAD', 'CHF', 'CNH', 'CZK', 'DKK', 'EUR', 'GBP', 'HKD', 'HUF',
  'ILS', 'JPY', 'MXN', 'NOK', 'NZD', 'PLN', 'RUB', 'SEK', 'SGD', 'THB',
  'TRY', 'USD', 'ZAR',
  // Metals quoted like currencies.
  'XAG', 'XAU', 'XPD', 'XPT',
};

const Set<String> _instrumentRoots = {
  // Indices
  'AUS200', 'EU50', 'FRA40', 'GER30', 'GER40', 'HK50', 'JP225', 'NAS100',
  'SPX500', 'UK100', 'US30', 'US100', 'US500', 'US2000', 'USTEC',
  // Energy / softs
  'BRENT', 'NGAS', 'UKOIL', 'USOIL', 'WTI', 'XBRUSD', 'XNGUSD', 'XTIUSD',
  // Crypto
  'ADAUSD', 'BCHUSD', 'BTCUSD', 'DOGEUSD', 'DOTUSD', 'ETHUSD', 'LTCUSD',
  'SOLUSD', 'XRPUSD',
};

const Map<String, String> _nameAliases = {
  'GOLD': 'XAUUSD',
  'GOLDSPOT': 'XAUUSD',
  'SPOTGOLD': 'XAUUSD',
  'SILVER': 'XAGUSD',
  'SILVERSPOT': 'XAGUSD',
  'SPOTSILVER': 'XAGUSD',
  'PLATINUM': 'XPTUSD',
  'PALLADIUM': 'XPDUSD',
  'OIL': 'USOIL',
  'CRUDE': 'USOIL',
  'CRUDEOIL': 'USOIL',
  'WTI': 'USOIL',
  'XTIUSD': 'USOIL',
  'XBRUSD': 'UKOIL',
  'BRENT': 'UKOIL',
  'NATGAS': 'NGAS',
  'XNGUSD': 'NGAS',
  'DOW': 'US30',
  'DJ30': 'US30',
  'WALLSTREET': 'US30',
  'NASDAQ': 'NAS100',
  'USTEC': 'NAS100',
  'US100': 'NAS100',
  'SP500': 'US500',
  'SPX500': 'US500',
  'DAX': 'GER40',
  'GER30': 'GER40',
  'FTSE100': 'UK100',
  'NIKKEI': 'JP225',
  'BITCOIN': 'BTCUSD',
  'ETHEREUM': 'ETHUSD',
};
