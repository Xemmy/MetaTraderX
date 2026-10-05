import '../utils/symbol_normalizer.dart';

/// One instrument as the connected MT5 terminal actually carries it.
///
/// [broker] is the exact Market Watch spelling -- the string that must go on
/// the wire, since MQL5's `SymbolSelect` is literal and case-sensitive.
/// [canonical] is its broker-independent id, computed bridge-side
/// (vps_bridge/src/utils/symbolMapper.ts): `XAUUSDm`, `XAUUSD.a` and `GOLD`
/// all canonicalize to `XAUUSD`. The app only needs the same rules to
/// canonicalize a *typed* symbol (utils/symbol_normalizer.dart, a mirror kept
/// honest by shared test vectors).
class BrokerSymbol {
  const BrokerSymbol({required this.broker, required this.canonical});

  factory BrokerSymbol.fromJson(Map<String, dynamic> json) {
    final broker = json['broker'] as String? ?? '';
    return BrokerSymbol(
      broker: broker,
      // An older bridge build that doesn't send `canonical` degrades to
      // "the broker name is its own id" -- exact matching still works, only
      // cross-broker aliasing (GOLD <-> XAUUSD) is lost.
      canonical: json['canonical'] as String? ?? broker,
    );
  }

  final String broker;
  final String canonical;

  /// True when [query] matches either spelling, case-insensitively --
  /// backs the picker's search field, where a trader typing "gold" should
  /// find `XAUUSDm` and one typing "xau" should find `GOLD`.
  bool matches(String query) {
    final needle = query.trim().toUpperCase();
    if (needle.isEmpty) return true;
    return broker.toUpperCase().contains(needle) || canonical.toUpperCase().contains(needle);
  }

  @override
  bool operator ==(Object other) =>
      other is BrokerSymbol && other.broker == broker && other.canonical == canonical;

  @override
  int get hashCode => Object.hash(broker, canonical);

  @override
  String toString() => 'BrokerSymbol($broker -> $canonical)';
}

/// The connected terminal's Market Watch, as the app knows it.
///
/// Populated from two wire messages that carry the same shape: the EA's
/// unsolicited `MARKET_WATCH_SYMBOLS` push (sent on every EA connect, and
/// replayed by the bridge to each newly connecting client) and the bridge's
/// `AVAILABLE_SYMBOLS` reply to an explicit `GET_AVAILABLE_SYMBOLS`.
class SymbolCatalog {
  const SymbolCatalog({this.symbols = const [], this.synced = false, this.truncated = false});

  /// Parses either wire form. `MARKET_WATCH_SYMBOLS` carries `entries`
  /// alongside the EA's raw `symbols` list; `AVAILABLE_SYMBOLS` carries the
  /// same pairs under `symbols`. Both are handled here so the notifier
  /// doesn't need two near-identical parsers.
  factory SymbolCatalog.fromJson(Map<String, dynamic> json) {
    final entries = json['entries'] ?? json['symbols'];
    final parsed = <BrokerSymbol>[];
    if (entries is List) {
      for (final entry in entries) {
        if (entry is Map) {
          final symbol = BrokerSymbol.fromJson(entry.cast<String, dynamic>());
          if (symbol.broker.isNotEmpty) parsed.add(symbol);
        } else if (entry is String && entry.isNotEmpty) {
          // Bare-string fallback: an older bridge relaying the EA's payload
          // through unenriched. No canonical ids, so no cross-broker
          // aliasing, but the picker still lists the right symbols.
          parsed.add(BrokerSymbol(broker: entry, canonical: entry));
        }
      }
    }

    return SymbolCatalog(
      symbols: parsed,
      // AVAILABLE_SYMBOLS states it explicitly (it can legitimately answer
      // "nothing cached yet"); a MARKET_WATCH_SYMBOLS push only ever exists
      // because a terminal reported in, so its arrival IS the sync.
      synced: json['synced'] as bool? ?? true,
      truncated: json['truncated'] as bool? ?? false,
    );
  }

  /// Ordered as the terminal's Market Watch is ordered.
  final List<BrokerSymbol> symbols;

  /// False until a terminal has actually reported its Market Watch. Lets the
  /// picker distinguish "MT5 hasn't reported in yet" from the (impossible)
  /// "this broker has no instruments", which need different empty states.
  final bool synced;

  /// True when the terminal's Market Watch was larger than the EA's
  /// per-message export cap and this list is a prefix of it.
  final bool truncated;

  bool get isEmpty => symbols.isEmpty;

  /// The terminal's own spelling for [requested], or null when it doesn't
  /// carry that instrument. Mirrors the bridge's resolution order: an exact
  /// hit always wins, so a symbol already addressed in the broker's own
  /// spelling is never rewritten onto another variant.
  BrokerSymbol? resolve(String requested) {
    final wanted = requested.trim();
    if (wanted.isEmpty || symbols.isEmpty) return null;

    for (final symbol in symbols) {
      if (symbol.broker == wanted) return symbol;
    }
    final upper = wanted.toUpperCase();
    for (final symbol in symbols) {
      if (symbol.broker.toUpperCase() == upper) return symbol;
    }

    // Several suffixed variants of one instrument can coexist in a single
    // Market Watch (`XAUUSD` alongside `XAUUSD.raw`). Same tie-break the
    // bridge uses -- plainest spelling first, then lexicographic -- so both
    // sides land on the same variant.
    // The typed symbol is canonicalized too (US100.cash -> NAS100), exactly as
    // the bridge does, so the check agrees with where the order will land.
    final wantedCanonical = normalizeSymbolId(wanted);
    final canonicalMatches = symbols.where((s) {
      final c = s.canonical.toUpperCase();
      return c == upper || (wantedCanonical.isNotEmpty && c == wantedCanonical);
    }).toList();
    if (canonicalMatches.isEmpty) return null;
    canonicalMatches.sort((a, b) {
      final byLength = a.broker.length.compareTo(b.broker.length);
      return byLength != 0 ? byLength : a.broker.compareTo(b.broker);
    });
    return canonicalMatches.first;
  }

  /// Whether the connected broker carries [symbol] in any spelling -- backs
  /// the picker's green "exists on this broker" badge. Always false while
  /// the catalog is unsynced: an unverified symbol must not be shown as
  /// confirmed.
  bool contains(String symbol) => resolve(symbol) != null;
}
