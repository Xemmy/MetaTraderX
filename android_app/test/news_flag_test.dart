import 'package:android_app/core/settings/feature_flags.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('FeatureFlags.showNews', () {
    test('defaults on -- purely informational, same reasoning as showAlerts', () {
      expect(const FeatureFlags().showNews, isTrue);
    });

    test('copyWith toggles it without disturbing the other flags', () {
      const flags = FeatureFlags(showStructureMap: false, showAlerts: false);
      final hidden = flags.copyWith(showNews: false);
      expect(hidden.showNews, isFalse);
      expect(hidden.showStructureMap, isFalse);
      expect(hidden.showAlerts, isFalse);
      expect(hidden.showPipsFields, isTrue);
    });

    test('an omitted argument leaves it alone', () {
      const flags = FeatureFlags(showNews: false);
      expect(flags.copyWith(showAlerts: false).showNews, isFalse);
    });
  });
}
