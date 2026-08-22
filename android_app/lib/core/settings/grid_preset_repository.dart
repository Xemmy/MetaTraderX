import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/grid_preset_config.dart';
import '../models/symbol_category.dart';

/// The Scalp Grid preset's shape, one [ScalpGridPresetConfig] per
/// [SymbolCategory] -- [SymbolCategory.all] carries no entry of its own,
/// since it isn't a real bucket a symbol can categorize into; a symbol that
/// doesn't fit any bucket falls back to [ScalpGridPresetConfig.defaultConfig]
/// via [forCategory].
class GridPresetBook {
  const GridPresetBook({required this.presetsByCategory});

  factory GridPresetBook.seeded() {
    return GridPresetBook(
      presetsByCategory: {
        for (final category in SymbolCategory.values)
          if (category != SymbolCategory.all)
            category: category == SymbolCategory.crypto
                ? ScalpGridPresetConfig.cryptoDefault
                : ScalpGridPresetConfig.defaultConfig,
      },
    );
  }

  factory GridPresetBook.fromJson(Map<String, dynamic> json) {
    final seeded = GridPresetBook.seeded().presetsByCategory;
    final merged = {...seeded};
    final raw = json['presetsByCategory'];
    if (raw is Map) {
      for (final entry in raw.entries) {
        if (entry.value is! Map) continue;
        for (final category in SymbolCategory.values) {
          if (category != SymbolCategory.all && category.name == entry.key) {
            merged[category] = ScalpGridPresetConfig.fromJson((entry.value as Map).cast<String, dynamic>());
            break;
          }
        }
      }
    }
    return GridPresetBook(presetsByCategory: merged);
  }

  final Map<SymbolCategory, ScalpGridPresetConfig> presetsByCategory;

  /// The saved config for [category], or [ScalpGridPresetConfig.defaultConfig]
  /// when [category] is null (unbucketed symbol) or has no saved entry.
  ScalpGridPresetConfig forCategory(SymbolCategory? category) {
    if (category == null) return ScalpGridPresetConfig.defaultConfig;
    return presetsByCategory[category] ?? ScalpGridPresetConfig.defaultConfig;
  }

  GridPresetBook withPreset(SymbolCategory category, ScalpGridPresetConfig config) {
    return GridPresetBook(presetsByCategory: {...presetsByCategory, category: config});
  }

  Map<String, dynamic> toJson() => {
        'presetsByCategory': {for (final entry in presetsByCategory.entries) entry.key.name: entry.value.toJson()},
      };
}

/// Persists the Scalp Grid preset book to SharedPreferences, same pattern as
/// [ExecutionPresetRepository]'s preset-book persistence.
class GridPresetRepository {
  static const _bookKey = 'grid_preset_book_v1';

  Future<GridPresetBook> loadBook() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_bookKey);
    if (raw == null) return GridPresetBook.seeded();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return GridPresetBook.seeded();
      return GridPresetBook.fromJson(decoded.cast<String, dynamic>());
    } catch (_) {
      // Corrupt/foreign-shaped local state must never crash the Grid form --
      // fall back to the seeded defaults, same as a fresh install.
      return GridPresetBook.seeded();
    }
  }

  Future<void> saveBook(GridPresetBook book) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_bookKey, jsonEncode(book.toJson()));
  }
}

final gridPresetRepositoryProvider = Provider<GridPresetRepository>((ref) => GridPresetRepository());

/// [loaded] is false only for the brief window between construction and the
/// first SharedPreferences read resolving -- same race-avoidance contract as
/// [ExecutionSettingsState.loaded].
class GridPresetSettingsState {
  const GridPresetSettingsState({required this.book, required this.loaded});

  final GridPresetBook book;
  final bool loaded;

  GridPresetSettingsState copyWith({GridPresetBook? book, bool? loaded}) {
    return GridPresetSettingsState(book: book ?? this.book, loaded: loaded ?? this.loaded);
  }
}

final gridPresetSettingsProvider = StateNotifierProvider<GridPresetSettingsNotifier, GridPresetSettingsState>((ref) {
  return GridPresetSettingsNotifier(ref.watch(gridPresetRepositoryProvider));
});

class GridPresetSettingsNotifier extends StateNotifier<GridPresetSettingsState> {
  GridPresetSettingsNotifier(this._repository)
      : super(GridPresetSettingsState(book: GridPresetBook.seeded(), loaded: false)) {
    _load();
  }

  final GridPresetRepository _repository;

  Future<void> _load() async {
    final book = await _repository.loadBook();
    state = GridPresetSettingsState(book: book, loaded: true);
  }

  void savePreset(SymbolCategory category, ScalpGridPresetConfig config) {
    final book = state.book.withPreset(category, config);
    state = state.copyWith(book: book);
    unawaited(_repository.saveBook(book));
  }

  void resetToDefault(SymbolCategory category) {
    final config = category == SymbolCategory.crypto
        ? ScalpGridPresetConfig.cryptoDefault
        : ScalpGridPresetConfig.defaultConfig;
    savePreset(category, config);
  }
}
