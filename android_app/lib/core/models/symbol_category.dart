import 'broker_symbol.dart';

/// Preset filter chips above the symbol picker's list. Purely a way to cut a
/// 200-symbol Market Watch down to the handful the trader is after -- these
/// buckets carry no trading meaning and never change which symbol is sent.
enum SymbolCategory {
  all('All'),
  fxMajors('FX Majors'),
  fxMinors('FX Minors'),
  metalsEnergy('Metals & Energy'),
  indices('Indices'),
  crypto('Crypto');

  const SymbolCategory(this.label);

  final String label;

  /// Whether [symbol] belongs in this bucket. Classification runs off the
  /// canonical id (see [BrokerSymbol.canonical]) so `XAUUSDm`, `XAUUSD.a`
  /// and `GOLD` all land in Metals & Energy together.
  bool contains(BrokerSymbol symbol) {
    if (this == SymbolCategory.all) return true;
    return categorize(symbol) == this;
  }
}

/// The eight currencies whose pairings with each other make up the majors
/// (USD-crossed) and the commonly-traded minors (the rest). Anything with a
/// leg outside this set is an exotic and lands under Minors, which doubles
/// as the picker's "other FX" bucket.
const _majorCurrencies = {'AUD', 'CAD', 'CHF', 'EUR', 'GBP', 'JPY', 'NZD', 'USD'};

/// Precious metals and energy, keyed on canonical id.
const _metalsEnergy = {
  'XAUUSD',
  'XAGUSD',
  'XPTUSD',
  'XPDUSD',
  'USOIL',
  'UKOIL',
  'NGAS',
};

/// Cash index CFDs, keyed on canonical id -- kept explicit rather than
/// pattern-matched, since index tickers share no common shape.
const _indices = {
  'AUS200',
  'EU50',
  'FRA40',
  'GER40',
  'HK50',
  'JP225',
  'NAS100',
  'UK100',
  'US30',
  'US500',
  'US2000',
};

/// Crypto CFDs, keyed on canonical id -- mirrors the crypto root list in
/// vps_bridge/src/utils/symbolMapper.ts's INSTRUMENT_ROOTS, which is what
/// computes [BrokerSymbol.canonical] in the first place.
const _crypto = {
  'ADAUSD',
  'BCHUSD',
  'BTCUSD',
  'DOGEUSD',
  'DOTUSD',
  'ETHUSD',
  'LTCUSD',
  'SOLUSD',
  'XRPUSD',
};

/// Which bucket [symbol] falls in, or null when it fits none of them
/// (equities, an unrecognized broker-specific instrument). Unbucketed
/// symbols are still fully selectable -- they just only show under `All`,
/// which is why `All` is the default chip.
SymbolCategory? categorize(BrokerSymbol symbol) {
  final id = symbol.canonical.toUpperCase();

  if (_metalsEnergy.contains(id)) return SymbolCategory.metalsEnergy;
  if (_indices.contains(id)) return SymbolCategory.indices;
  if (_crypto.contains(id)) return SymbolCategory.crypto;

  if (id.length == 6) {
    final base = id.substring(0, 3);
    final quote = id.substring(3);
    // Metals quote like FX pairs (XAU/USD) but belong with the metals --
    // caught by _metalsEnergy above, so anything still here is real FX.
    if (_majorCurrencies.contains(base) && _majorCurrencies.contains(quote)) {
      return (base == 'USD' || quote == 'USD') ? SymbolCategory.fxMajors : SymbolCategory.fxMinors;
    }
    // One recognizable currency leg is enough to call it FX; an exotic
    // (USDTRY, EURPLN, ...) is more useful under Minors than nowhere.
    if (_majorCurrencies.contains(base) || _majorCurrencies.contains(quote)) {
      return SymbolCategory.fxMinors;
    }
  }

  return null;
}
