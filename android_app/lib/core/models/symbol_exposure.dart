/// One symbol's aggregated exposure, as computed by vps_bridge from its
/// most recently relayed BASKET_STATUS (src/analysis/symbolExposure.ts).
/// Backs the Cumulative Exposure & Risk Engine's [CumulativeRiskPreview]
/// widget: `openLots`/`activeRiskUsd` describe what's *already* committed to
/// this symbol, before whatever a trader is about to add on top.
class SymbolExposureEntry {
  const SymbolExposureEntry({
    required this.symbol,
    required this.openLots,
    required this.pendingLots,
    required this.activeRiskUsd,
  });

  factory SymbolExposureEntry.fromJson(Map<String, dynamic> json) {
    return SymbolExposureEntry(
      symbol: json['symbol'] as String,
      openLots: (json['openLots'] as num).toDouble(),
      pendingLots: (json['pendingLots'] as num).toDouble(),
      activeRiskUsd: (json['activeRiskUsd'] as num).toDouble(),
    );
  }

  final String symbol;
  final double openLots;

  /// Total volume resting in working/pending orders on this symbol, summed
  /// by the bridge from BASKET_STATUS's `pendingOrders` (a grid's legs that
  /// haven't filled yet). Stays 0 against an EA build older than that
  /// field, which reported open positions only.
  final double pendingLots;
  final double activeRiskUsd;

  static const zero = SymbolExposureEntry(symbol: '', openLots: 0, pendingLots: 0, activeRiskUsd: 0);
}

/// Mirrors vps_bridge's bridge-derived (not EA-originated) SYMBOL_EXPOSURE
/// broadcast (src/schemas/types.ts's SymbolExposurePayload): every symbol
/// with at least one open position on the reporting account, pushed
/// immediately after each BASKET_STATUS relay.
class SymbolExposurePayload {
  const SymbolExposurePayload({required this.entries, required this.timestamp});

  factory SymbolExposurePayload.fromJson(Map<String, dynamic> json) {
    final entriesJson = json['entries'];
    return SymbolExposurePayload(
      entries: entriesJson is List
          ? entriesJson.map((e) => SymbolExposureEntry.fromJson((e as Map).cast<String, dynamic>())).toList()
          : const [],
      timestamp: json['timestamp'] as int? ?? 0,
    );
  }

  final List<SymbolExposureEntry> entries;
  final int timestamp;

  /// Case-insensitive lookup, same tolerance as [AccountSnapshot.symbolInfoForSymbol].
  SymbolExposureEntry? forSymbol(String symbol) {
    final wanted = symbol.trim().toUpperCase();
    for (final entry in entries) {
      if (entry.symbol.toUpperCase() == wanted) return entry;
    }
    return null;
  }
}
