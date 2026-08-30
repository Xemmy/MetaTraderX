import 'package:android_app/core/settings/feature_flags.dart';
import 'package:flutter_test/flutter_test.dart';

/// The Market Sessions card shipped with no visibility flag, which
/// `docs/DESIGN_SYSTEM.md` rule 3 calls a Dynamic Visibility Engine
/// regression that no test catches. These are that test.
void main() {
  group('FeatureFlags.showMarketSessions', () {
    test('defaults on -- informational only, same reasoning as showNews', () {
      expect(const FeatureFlags().showMarketSessions, isTrue);
    });

    test('copyWith toggles it without disturbing the other flags', () {
      const flags = FeatureFlags(showStructureMap: false, showAlerts: false);
      final hidden = flags.copyWith(showMarketSessions: false);
      expect(hidden.showMarketSessions, isFalse);
      expect(hidden.showStructureMap, isFalse);
      expect(hidden.showAlerts, isFalse);
      expect(hidden.showNews, isTrue);
    });

    test('an omitted argument leaves it alone', () {
      const flags = FeatureFlags(showMarketSessions: false);
      expect(flags.copyWith(showAlerts: false).showMarketSessions, isFalse);
    });
  });
}
