import 'dart:async';

import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'theme_mode_repository.dart';

final themeModeRepositoryProvider = Provider<ThemeModeRepository>((ref) => ThemeModeRepository());

/// The active Light/Dark/System choice.
///
/// Shape is deliberately identical to [featureFlagsProvider]: start at the
/// default, load the persisted value asynchronously, and have every setter
/// update state immediately (so the UI switches the instant it is tapped)
/// while persisting in the background.
final themeModeProvider = StateNotifierProvider<ThemeModeNotifier, ThemeMode>((ref) {
  return ThemeModeNotifier(ref.watch(themeModeRepositoryProvider));
});

class ThemeModeNotifier extends StateNotifier<ThemeMode> {
  ThemeModeNotifier(this._repository) : super(ThemeMode.system) {
    _load();
  }

  final ThemeModeRepository _repository;

  Future<void> _load() async {
    state = await _repository.load();
  }

  void setThemeMode(ThemeMode mode) {
    if (state == mode) return;
    state = mode;
    unawaited(_repository.save(mode));
  }
}
