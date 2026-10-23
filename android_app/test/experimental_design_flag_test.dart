import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:android_app/core/settings/feature_flag_catalog.dart';
import 'package:android_app/core/settings/feature_flags.dart';
import 'package:android_app/core/settings/feature_flags_providers.dart';
import 'package:android_app/core/settings/feature_flags_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('FeatureFlags.useExperimentalDesign', () {
    test('defaults to off', () {
      expect(const FeatureFlags().useExperimentalDesign, isFalse);
    });

    test('copyWith toggles it without touching other flags', () {
      final on = const FeatureFlags().copyWith(useExperimentalDesign: true);
      expect(on.useExperimentalDesign, isTrue);
      expect(on.showNews, const FeatureFlags().showNews);
    });

    test('persists and reloads', () async {
      SharedPreferences.setMockInitialValues({});
      final repo = FeatureFlagsRepository();
      expect((await repo.load()).useExperimentalDesign, isFalse);
      await repo.save(const FeatureFlags(useExperimentalDesign: true));
      expect((await repo.load()).useExperimentalDesign, isTrue);
    });

    test('is listed under the Dashboard section of the catalogue', () {
      final d = kFeatureFlagCatalog.singleWhere((f) => f.id == 'experimental_design');
      expect(d.section, SettingsSection.dashboard);
      expect(d.read(const FeatureFlags(useExperimentalDesign: true)), isTrue);
    });

    test('reset to defaults turns it off', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(featureFlagsProvider.notifier);
      notifier.setUseExperimentalDesign(true);
      expect(container.read(featureFlagsProvider).useExperimentalDesign, isTrue);
      notifier.resetToDefaults();
      expect(container.read(featureFlagsProvider).useExperimentalDesign, isFalse);
    });
  });
}
