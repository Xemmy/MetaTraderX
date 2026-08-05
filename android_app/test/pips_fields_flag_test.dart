import 'package:android_app/core/settings/feature_flags.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('FeatureFlags.showPipsFields', () {
    test('defaults on, so the pips boxes stay unless the trader hides them', () {
      expect(const FeatureFlags().showPipsFields, isTrue);
    });

    test('copyWith toggles it without disturbing the other flags', () {
      const flags = FeatureFlags(showStructureMap: false, showNetworkLatency: false);
      final hidden = flags.copyWith(showPipsFields: false);
      expect(hidden.showPipsFields, isFalse);
      expect(hidden.showStructureMap, isFalse);
      expect(hidden.showNetworkLatency, isFalse);
      expect(hidden.showEmergencyNukeButtons, isTrue);
    });

    test('an omitted argument leaves it alone', () {
      const flags = FeatureFlags(showPipsFields: false);
      expect(flags.copyWith(showNetworkLatency: true).showPipsFields, isFalse);
    });
  });
}
