import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/execution_preset.dart';

/// Persists the Command Bar's per-symbol execution presets (Strategy, Lots,
/// SL/TP pips) to SharedPreferences as one JSON blob keyed by symbol --
/// device-local UI preference, not sensitive, same storage reasoning as
/// [WatchlistRepository]/[FeatureFlagsRepository].
class ExecutionPresetRepository {
  static const _key = 'execution_presets_by_symbol';

  Future<Map<String, ExecutionPreset>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      return {
        for (final entry in decoded.entries)
          if (entry.value is Map) entry.key as String: ExecutionPreset.fromJson((entry.value as Map).cast<String, dynamic>()),
      };
    } catch (_) {
      // Corrupt/foreign-shaped local state must never crash the Execution
      // screen -- fall back to no saved presets, same as a fresh install.
      return {};
    }
  }

  Future<void> save(Map<String, ExecutionPreset> presetsBySymbol) async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = jsonEncode({for (final entry in presetsBySymbol.entries) entry.key: entry.value.toJson()});
    await prefs.setString(_key, encoded);
  }
}

final executionPresetRepositoryProvider = Provider<ExecutionPresetRepository>((ref) => ExecutionPresetRepository());

/// Reactive per-symbol preset map, same load-then-mutate-optimistically
/// pattern as [watchlistProvider].
final executionPresetsProvider = StateNotifierProvider<ExecutionPresetsNotifier, Map<String, ExecutionPreset>>((ref) {
  return ExecutionPresetsNotifier(ref.watch(executionPresetRepositoryProvider));
});

class ExecutionPresetsNotifier extends StateNotifier<Map<String, ExecutionPreset>> {
  ExecutionPresetsNotifier(this._repository) : super(const {}) {
    _load();
  }

  final ExecutionPresetRepository _repository;

  Future<void> _load() async {
    state = await _repository.load();
  }

  /// The saved preset for [symbol], or a fresh default (10-pip SL) when this
  /// symbol has never been saved -- callers use this to seed the Command
  /// Bar's fields whenever the symbol dropdown changes.
  ExecutionPreset forSymbol(String symbol) => state[symbol.trim().toUpperCase()] ?? const ExecutionPreset();

  void save(String symbol, ExecutionPreset preset) {
    final key = symbol.trim().toUpperCase();
    if (key.isEmpty) return;
    state = {...state, key: preset};
    unawaited(_repository.save(state));
  }
}
