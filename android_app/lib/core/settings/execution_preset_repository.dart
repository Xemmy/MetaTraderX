import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/execution_preset.dart';

/// Persists the Command Bar's preset book (per-strategy named SL/TP chips)
/// and the trader's sticky ticket prefs (strategy, selected preset, size
/// mode/value) to SharedPreferences.
///
/// v2: the previous key (`execution_presets_by_symbol`) stored one
/// SL/TP/lots/strategy blob per symbol, auto-saved on every keystroke. That
/// design raced its own async load -- a screen built before the read
/// finished would show hardcoded defaults, then immediately persist those
/// defaults over whatever was actually saved. Presets are now explicit
/// (named, saved by a deliberate action) and scoped to strategy rather than
/// symbol, which also sidesteps the race: nothing auto-writes on keystroke.
class ExecutionPresetRepository {
  static const _bookKey = 'execution_preset_book_v2';
  static const _prefsKey = 'execution_prefs_v2';

  Future<PresetBook> loadBook() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_bookKey);
    if (raw == null) return PresetBook.seeded();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return PresetBook.seeded();
      final book = PresetBook.fromJson(decoded.cast<String, dynamic>());
      // A book with no chips at all for any strategy is indistinguishable
      // from a fresh install -- fall back to seeded content rather than
      // showing an empty row.
      return book.presetsByStrategy.values.every((list) => list.isEmpty) ? PresetBook.seeded() : book;
    } catch (_) {
      // Corrupt/foreign-shaped local state must never crash the Execution
      // screen -- fall back to the seeded defaults, same as a fresh install.
      return PresetBook.seeded();
    }
  }

  Future<void> saveBook(PresetBook book) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_bookKey, jsonEncode(book.toJson()));
  }

  Future<ExecutionPrefs> loadPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_prefsKey);
    if (raw == null) return const ExecutionPrefs();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const ExecutionPrefs();
      return ExecutionPrefs.fromJson(decoded.cast<String, dynamic>());
    } catch (_) {
      return const ExecutionPrefs();
    }
  }

  Future<void> savePrefs(ExecutionPrefs prefs) async {
    final sharedPrefs = await SharedPreferences.getInstance();
    await sharedPrefs.setString(_prefsKey, jsonEncode(prefs.toJson()));
  }
}

final executionPresetRepositoryProvider = Provider<ExecutionPresetRepository>((ref) => ExecutionPresetRepository());

/// [ExecutionPresetsNotifier]'s state. [loaded] is false only for the brief
/// window between construction and the first SharedPreferences read
/// resolving -- consumers must gate seeding their local form state on this
/// flag (or `ref.listen` for the false->true transition) instead of reading
/// [book]/[prefs] on a single post-frame callback, which is exactly the race
/// that used to silently drop saved presets.
class ExecutionSettingsState {
  const ExecutionSettingsState({required this.book, required this.prefs, required this.loaded});

  final PresetBook book;
  final ExecutionPrefs prefs;
  final bool loaded;

  ExecutionSettingsState copyWith({PresetBook? book, ExecutionPrefs? prefs, bool? loaded}) {
    return ExecutionSettingsState(
      book: book ?? this.book,
      prefs: prefs ?? this.prefs,
      loaded: loaded ?? this.loaded,
    );
  }
}

final executionSettingsProvider = StateNotifierProvider<ExecutionPresetsNotifier, ExecutionSettingsState>((ref) {
  return ExecutionPresetsNotifier(ref.watch(executionPresetRepositoryProvider));
});

class ExecutionPresetsNotifier extends StateNotifier<ExecutionSettingsState> {
  ExecutionPresetsNotifier(this._repository)
      : super(ExecutionSettingsState(book: PresetBook.seeded(), prefs: const ExecutionPrefs(), loaded: false)) {
    _load();
  }

  final ExecutionPresetRepository _repository;

  Future<void> _load() async {
    final results = await Future.wait([_repository.loadBook(), _repository.loadPrefs()]);
    state = ExecutionSettingsState(book: results[0] as PresetBook, prefs: results[1] as ExecutionPrefs, loaded: true);
  }

  void savePreset(ExecutionStrategy strategy, NamedPreset preset) {
    final existing = state.book.forStrategy(strategy);
    final index = existing.indexWhere((p) => p.id == preset.id);
    // Deliberately not `cond ? [a, b] : [c]..[i] = x` -- cascade (`..`) binds
    // *looser* than the conditional operator in Dart, so that form applies
    // the cascade to the ternary's result regardless of which branch was
    // taken, not just the else-branch list. With index == -1 that reaches
    // for a negative index on the freshly-appended list and throws
    // RangeError instead of appending.
    final List<NamedPreset> updated;
    if (index == -1) {
      updated = [...existing, preset];
    } else {
      updated = [...existing];
      updated[index] = preset;
    }
    final book = state.book.withPresets(strategy, updated);
    state = state.copyWith(book: book);
    unawaited(_repository.saveBook(book));
  }

  void deletePreset(ExecutionStrategy strategy, String presetId) {
    final updated = state.book.forStrategy(strategy).where((p) => p.id != presetId).toList();
    final book = state.book.withPresets(strategy, updated);
    state = state.copyWith(book: book);
    unawaited(_repository.saveBook(book));
    if (state.prefs.presetId == presetId) {
      updatePrefs(state.prefs.copyWith(clearPresetId: true));
    }
  }

  void updatePrefs(ExecutionPrefs prefs) {
    state = state.copyWith(prefs: prefs);
    unawaited(_repository.savePrefs(prefs));
  }
}
