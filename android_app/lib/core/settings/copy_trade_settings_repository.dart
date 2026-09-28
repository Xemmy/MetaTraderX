import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/copy_trade.dart';

/// Persists [CopyTradeSettings] -- which accounts orders are copied to, and
/// at what size -- in SharedPreferences.
///
/// Plain (non-secure) storage, same as the theme and feature flags: it is a
/// device-local preference naming account ids, not a credential.
class CopyTradeSettingsRepository {
  static const _key = 'copy_trade_settings_v1';

  Future<CopyTradeSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null) return const CopyTradeSettings();
    try {
      return CopyTradeSettings.fromJson(jsonDecode(raw));
    } catch (_) {
      // A corrupt entry must never leave copying half-armed: read it as off.
      return const CopyTradeSettings();
    }
  }

  Future<void> save(CopyTradeSettings settings) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(settings.toJson()));
  }
}

final copyTradeSettingsRepositoryProvider = Provider<CopyTradeSettingsRepository>(
  (ref) => CopyTradeSettingsRepository(),
);

/// The live copy-trading setup. Same shape as themeModeProvider: starts at
/// the default (copying off), loads the saved value asynchronously, and
/// every setter updates state at once while persisting in the background.
final copyTradeSettingsProvider = StateNotifierProvider<CopyTradeSettingsNotifier, CopyTradeSettings>((ref) {
  return CopyTradeSettingsNotifier(ref.watch(copyTradeSettingsRepositoryProvider));
});

class CopyTradeSettingsNotifier extends StateNotifier<CopyTradeSettings> {
  CopyTradeSettingsNotifier(this._repository) : super(const CopyTradeSettings()) {
    _load();
  }

  final CopyTradeSettingsRepository _repository;

  /// Set once the first write lands, so a slow initial load can never
  /// overwrite a choice the trader already made.
  bool _touched = false;

  Future<void> _load() async {
    final loaded = await _repository.load();
    if (!mounted || _touched) return;
    state = loaded;
  }

  void _update(CopyTradeSettings next) {
    _touched = true;
    state = next;
    unawaited(_repository.save(next));
  }

  void setEnabled(bool enabled) => _update(state.copyWith(enabled: enabled));

  void setMatchStopsAcrossBrokers(bool value) => _update(state.copyWith(matchStopsAcrossBrokers: value));

  void setTarget(CopyTarget target) => _update(state.withTarget(target));
}
