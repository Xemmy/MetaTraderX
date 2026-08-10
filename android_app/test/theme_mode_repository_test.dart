import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter_test/flutter_test.dart';
import 'package:android_app/core/theme/theme_mode_providers.dart';
import 'package:android_app/core/theme/theme_mode_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues(const {}));

  group('ThemeModeRepository', () {
    test('defaults to following the system when nothing is stored', () async {
      expect(await ThemeModeRepository().load(), ThemeMode.system);
    });

    test('round-trips every mode', () async {
      final repo = ThemeModeRepository();
      for (final mode in ThemeMode.values) {
        await repo.save(mode);
        expect(await repo.load(), mode, reason: 'failed to round-trip $mode');
      }
    });

    test('stores a stable string, not the enum index', () async {
      // An index would silently re-point if ThemeMode ever gained a value,
      // turning a trader's saved "dark" into something else on upgrade.
      await ThemeModeRepository().save(ThemeMode.dark);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('ui_theme_mode'), 'dark');
    });

    test('falls back to system on an unrecognised stored value', () async {
      SharedPreferences.setMockInitialValues(const {'ui_theme_mode': 'solarized'});
      expect(await ThemeModeRepository().load(), ThemeMode.system);
    });
  });

  group('ThemeModeNotifier', () {
    test('starts at system, then adopts the persisted value', () async {
      SharedPreferences.setMockInitialValues(const {'ui_theme_mode': 'light'});
      final notifier = ThemeModeNotifier(ThemeModeRepository());

      expect(notifier.state, ThemeMode.system);
      await Future<void>.delayed(Duration.zero);
      expect(notifier.state, ThemeMode.light);
    });

    test('setThemeMode updates immediately and persists', () async {
      final notifier = ThemeModeNotifier(ThemeModeRepository());
      await Future<void>.delayed(Duration.zero);

      notifier.setThemeMode(ThemeMode.dark);
      expect(notifier.state, ThemeMode.dark, reason: 'UI must switch on tap, not after the write');

      await Future<void>.delayed(Duration.zero);
      expect(await ThemeModeRepository().load(), ThemeMode.dark);
    });

    test('setting the current mode again is a no-op', () async {
      final notifier = ThemeModeNotifier(ThemeModeRepository());
      await Future<void>.delayed(Duration.zero);

      var notifications = 0;
      notifier.addListener((_) => notifications++);
      notifications = 0;

      notifier.setThemeMode(ThemeMode.system);
      expect(notifications, 0);
    });
  });
}
