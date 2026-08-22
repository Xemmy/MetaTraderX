import '../models/broker_symbol.dart';

/// Trader slang and spaced/slashed pair forms `SymbolCatalog.resolve` (and
/// the bridge's `normalizeSymbolId`) don't cover -- see
/// docs/TEXT_TO_TRADES_PLAN.md's "Gaps to fill in a new NL layer in front of
/// it". Deliberately a small, explicit table living in this NL layer alone:
/// `normalizeSymbolId` (vps_bridge/src/utils/symbolMapper.ts) is on the hot
/// resolve path for every wire message and is NOT edited for this feature.
/// Keys are upper-cased trader phrases; values are canonical ids that
/// [SymbolCatalog.resolve] already understands.
const Map<String, String> _slangAliases = {
  'CABLE': 'GBPUSD',
  'AUSSIE': 'AUDUSD',
  'KIWI': 'NZDUSD',
  'LOONIE': 'USDCAD',
  'EURO': 'EURUSD',
  'BTC': 'BTCUSD',
  'ETH': 'ETHUSD',
  'SPX': 'US500',
  'S&P': 'US500',
};

/// Resolves one trade-text phrase (e.g. "gold", "cable", "EUR/USD") to a real
/// symbol on this account's broker, or null if it cannot be matched with
/// confidence. Never guesses past what [SymbolCatalog] actually confirms
/// exists -- this only widens what counts as an exact/canonical hit, it never
/// fuzzy-matches (docs/TEXT_TO_TRADES_PLAN.md's "Unresolvable input is
/// shown, never guessed" safety invariant).
///
/// Tried in order: the phrase as typed, a spaced/slashed form collapsed to
/// one token ("EUR/USD" / "EUR USD" -> "EURUSD"), then the slang table above.
/// [modelGuess] -- the LLM's own canonical guess for this leg -- is tried
/// last and only as a literal catalog lookup, never trusted directly: it
/// still has to actually exist in [catalog] to be used.
BrokerSymbol? resolveTradeTextSymbol(String phrase, SymbolCatalog catalog, {String? modelGuess}) {
  final direct = catalog.resolve(phrase);
  if (direct != null) return direct;

  final compact = phrase.trim().toUpperCase().replaceAll(RegExp(r'[\s/\-]+'), '');
  if (compact.isNotEmpty) {
    final compactMatch = catalog.resolve(compact);
    if (compactMatch != null) return compactMatch;

    final aliased = _slangAliases[compact];
    if (aliased != null) {
      final aliasMatch = catalog.resolve(aliased);
      if (aliasMatch != null) return aliasMatch;
    }
  }

  if (modelGuess != null && modelGuess.trim().isNotEmpty) {
    final guessMatch = catalog.resolve(modelGuess.trim());
    if (guessMatch != null) return guessMatch;
  }

  return null;
}
