import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Uppercases and strips anything that isn't `A-Z`, `0-9` or `.` from a
/// user-typed watchlist symbol. Shared by the Market Watch add-field and
/// the TradingView chart screen: the symbol ends up interpolated into an
/// HTML/JS string for the webview, so this whitelist is what makes that
/// interpolation injection-proof, not just cosmetic.
String sanitizeWatchlistSymbol(String raw) => raw.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9.]'), '');

/// Persists the Activity tab's Market Watch favorite-pairs list to
/// SharedPreferences -- device-local UI preference, not sensitive, same
/// storage reasoning as [FeatureFlagsRepository].
class WatchlistRepository {
  static const _symbolsKey = 'market_watch_symbols';

  /// Starter list shown until the user edits it -- ordinary majors plus
  /// gold/BTC, purely a convenience default with no broker meaning.
  static const List<String> defaultSymbols = ['EURUSD', 'GBPUSD', 'USDJPY', 'XAUUSD', 'BTCUSD'];

  Future<List<String>> load() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getStringList(_symbolsKey) ?? defaultSymbols;
  }

  Future<void> save(List<String> symbols) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_symbolsKey, symbols);
  }
}

final watchlistRepositoryProvider = Provider<WatchlistRepository>((ref) => WatchlistRepository());

/// Reactive, ordered Market Watch list. Same pattern as
/// [featureFlagsProvider]: starts with defaults, loads the persisted list
/// asynchronously, and every mutation updates state immediately while
/// persisting in the background.
final watchlistProvider = StateNotifierProvider<WatchlistNotifier, List<String>>((ref) {
  return WatchlistNotifier(ref.watch(watchlistRepositoryProvider));
});

class WatchlistNotifier extends StateNotifier<List<String>> {
  WatchlistNotifier(this._repository) : super(WatchlistRepository.defaultSymbols) {
    _load();
  }

  final WatchlistRepository _repository;

  Future<void> _load() async {
    state = await _repository.load();
  }

  /// Sanitizes and appends [rawSymbol]; empty-after-sanitize and duplicate
  /// symbols are silently ignored.
  void add(String rawSymbol) {
    final symbol = sanitizeWatchlistSymbol(rawSymbol);
    if (symbol.isEmpty || state.contains(symbol)) return;
    _update([...state, symbol]);
  }

  void remove(String symbol) => _update(state.where((s) => s != symbol).toList());

  /// [oldIndex]/[newIndex] follow ReorderableListView's onReorder
  /// convention, where newIndex still counts the item being moved.
  void reorder(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= state.length) return;
    final list = [...state];
    var insertAt = newIndex > oldIndex ? newIndex - 1 : newIndex;
    insertAt = insertAt.clamp(0, list.length - 1);
    final symbol = list.removeAt(oldIndex);
    list.insert(insertAt, symbol);
    _update(list);
  }

  void _update(List<String> next) {
    state = next;
    unawaited(_repository.save(next));
  }
}
