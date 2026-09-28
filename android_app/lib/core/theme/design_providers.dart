import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_design.dart';

/// Persists the chosen [AppDesign] in SharedPreferences, same device-local
/// stance as ThemeModeRepository. Stored by id, never by index.
class DesignRepository {
  static const _key = 'ui_design';

  Future<AppDesign> load() async {
    final prefs = await SharedPreferences.getInstance();
    return AppDesign.fromId(prefs.getString(_key));
  }

  Future<void> save(AppDesign design) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, design.id);
  }
}

final designRepositoryProvider = Provider<DesignRepository>((ref) => DesignRepository());

/// The active design. Same shape as themeModeProvider: starts at the classic
/// default, loads the saved choice, and switches the instant it is tapped.
final designProvider = StateNotifierProvider<DesignNotifier, AppDesign>((ref) {
  return DesignNotifier(ref.watch(designRepositoryProvider));
});

class DesignNotifier extends StateNotifier<AppDesign> {
  DesignNotifier(this._repository) : super(AppDesign.classic) {
    _load();
  }

  final DesignRepository _repository;
  bool _touched = false;

  Future<void> _load() async {
    final loaded = await _repository.load();
    if (!mounted || _touched) return;
    state = loaded;
  }

  void setDesign(AppDesign design) {
    _touched = true;
    if (state == design) return;
    state = design;
    unawaited(_repository.save(design));
  }
}
