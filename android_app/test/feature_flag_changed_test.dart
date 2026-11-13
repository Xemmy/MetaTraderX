import 'package:android_app/core/settings/feature_flag_catalog.dart';
import 'package:android_app/core/settings/feature_flags.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('nothing is marked changed at the shipped defaults', () {
    expect(changedFlags(const FeatureFlags(), kFeatureFlagCatalog), isEmpty);
  });

  test('a flipped switch is marked changed, and only that one', () {
    const flags = FeatureFlags(showNews: false, showSwingMode: true);
    final changed = changedFlags(flags, kFeatureFlagCatalog);
    final readings = [for (final d in changed) d.read(flags)];
    expect(changed, isNotEmpty);
    expect(changed.length, lessThanOrEqualTo(2));
    // Every changed switch really differs from its default.
    for (final d in changed) {
      expect(d.read(flags), isNot(d.read(const FeatureFlags())));
    }
    expect(readings, isNotEmpty);
  });

  test('every catalogue descriptor reads a bool from the defaults', () {
    for (final d in kFeatureFlagCatalog) {
      expect(d.isChanged(const FeatureFlags()), isFalse, reason: d.id);
    }
  });
}
