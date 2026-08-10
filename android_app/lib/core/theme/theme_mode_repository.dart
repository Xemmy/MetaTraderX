import 'package:flutter/material.dart' show ThemeMode;
import 'package:shared_preferences/shared_preferences.dart';

/// Persists the trader's Light/Dark/System choice to SharedPreferences.
///
/// Plain (non-secure) storage, mirroring [FeatureFlagsRepository]: this is a
/// device-local UI preference, not a credential. It deliberately does **not**
/// live on `BridgeSettings`, which is in secure storage because it carries the
/// HMAC secret and JWT -- and which reads back `null` until first-run setup
/// completes, whereas SetupScreen itself needs a theme to render.
class ThemeModeRepository {
  static const _key = 'ui_theme_mode';

  static const _system = 'system';
  static const _light = 'light';
  static const _dark = 'dark';

  Future<ThemeMode> load() async {
    final prefs = await SharedPreferences.getInstance();
    return _decode(prefs.getString(_key));
  }

  Future<void> save(ThemeMode mode) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, _encode(mode));
  }

  /// Stored as a stable string, not [ThemeMode.index]: an index would silently
  /// re-point if the enum ever gained a value, turning a trader's saved "dark"
  /// into something else on upgrade.
  static String _encode(ThemeMode mode) => switch (mode) {
        ThemeMode.light => _light,
        ThemeMode.dark => _dark,
        ThemeMode.system => _system,
      };

  /// Anything unrecognised -- absent key, or a value written by a future
  /// version -- falls back to following the system.
  static ThemeMode _decode(String? raw) => switch (raw) {
        _light => ThemeMode.light,
        _dark => ThemeMode.dark,
        _ => ThemeMode.system,
      };
}
