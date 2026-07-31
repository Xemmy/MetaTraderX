import 'package:android_app/core/models/reset_zone.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ResetZonePayload', () {
    test('omits level when not given -- resets every exhausted level in the grid', () {
      expect(
        const ResetZonePayload(orderId: 'grid-1').toJson(),
        {'orderId': 'grid-1'},
      );
    });

    test('includes level when given -- resets just that one level', () {
      expect(
        const ResetZonePayload(orderId: 'grid-1', level: 3).toJson(),
        {'orderId': 'grid-1', 'level': 3},
      );
    });

    test('level 0 is a real value, not treated as absent', () {
      expect(
        const ResetZonePayload(orderId: 'grid-1', level: 0).toJson(),
        {'orderId': 'grid-1', 'level': 0},
      );
    });
  });
}
