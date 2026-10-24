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
    test('defaults to on', () {
      expect(const FeatureFlags().useExperimentalDesign, isTrue);
    });

    test('copyWith toggles it without touching other flags', () {
      final off = const FeatureFlags().copyWith(useExperimentalDesign: false);
      expect(off.useExperimentalDesign, isFalse);
      expect(off.showNews, const FeatureFlags().showNews);
    });

    test('persists and reloads', () async {
      SharedPreferences.setMockInitialValues({});
      final repo = FeatureFlagsRepository();
      expect((await repo.load()).useExperimentalDesign, isTrue);
      await repo.save(const FeatureFlags(useExperimentalDesign: false));
      expect((await repo.load()).useExperimentalDesign, isFalse);
    });

    test('a pre-default install that saved the old key still gets the new look', () async {
      SharedPreferences.setMockInitialValues({'feature_experimental_design': false});
      expect((await FeatureFlagsRepository().load()).useExperimentalDesign, isTrue);
    });

    test('is listed under the Appearance section of the catalogue', () {
      final d = kFeatureFlagCatalog.singleWhere((f) => f.id == 'experimental_design');
      expect(d.section, SettingsSection.appearance);
      expect(d.read(const FeatureFlags(useExperimentalDesign: true)), isTrue);
    });

    test('reset to defaults turns it back on', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(featureFlagsProvider.notifier);
      notifier.setUseExperimentalDesign(false);
      expect(container.read(featureFlagsProvider).useExperimentalDesign, isFalse);
      notifier.resetToDefaults();
      expect(container.read(featureFlagsProvider).useExperimentalDesign, isTrue);
    });
  });
}
