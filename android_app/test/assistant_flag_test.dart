import 'package:flutter_test/flutter_test.dart';
import 'package:android_app/core/settings/feature_flag_catalog.dart';
import 'package:android_app/core/settings/feature_flags.dart';
import 'package:android_app/core/settings/feature_flags_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('FeatureFlags.showAssistant', () {
    test('defaults to off', () {
      expect(const FeatureFlags().showAssistant, isFalse);
    });

    test('copyWith toggles it without touching other flags', () {
      final on = const FeatureFlags().copyWith(showAssistant: true);
      expect(on.showAssistant, isTrue);
      expect(on.showNews, const FeatureFlags().showNews);
    });

    test('persists and reloads', () async {
      SharedPreferences.setMockInitialValues({});
      final repo = FeatureFlagsRepository();
      expect((await repo.load()).showAssistant, isFalse);
      await repo.save(const FeatureFlags(showAssistant: true));
      expect((await repo.load()).showAssistant, isTrue);
    });

    test('is listed in the settings catalogue', () {
      final d = kFeatureFlagCatalog.singleWhere((f) => f.id == 'show_assistant');
      expect(d.read(const FeatureFlags(showAssistant: true)), isTrue);
    });
  });

  group('FeatureFlags.assistantSettingsChanges', () {
    test('defaults to off, copyWith toggles, persists and is in the catalogue', () async {
      expect(const FeatureFlags().assistantSettingsChanges, isFalse);
      expect(const FeatureFlags().copyWith(assistantSettingsChanges: true).assistantSettingsChanges, isTrue);

      SharedPreferences.setMockInitialValues({});
      final repo = FeatureFlagsRepository();
      expect((await repo.load()).assistantSettingsChanges, isFalse);
      await repo.save(const FeatureFlags(assistantSettingsChanges: true));
      expect((await repo.load()).assistantSettingsChanges, isTrue);

      final d = kFeatureFlagCatalog.singleWhere((f) => f.id == 'assistant_settings_changes');
      expect(d.read(const FeatureFlags(assistantSettingsChanges: true)), isTrue);
    });
  });
}
