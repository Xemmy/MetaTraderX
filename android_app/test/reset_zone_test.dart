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

  group('ResetZoneResultPayload', () {
    // The ACK ("Zone guard reset") fires the same way whether or not
    // anything was exhausted -- this is the real outcome, and its summary
    // is what the app shows instead of that unconditional toast.
    test('says how many levels were reset when the grid was targeted whole', () {
      final result = ResetZoneResultPayload.fromJson(const {
        'deployId': 'grid-1',
        'level': -1,
        'resetCount': 2,
        'timestamp': 1735689600000,
      });
      expect(result.level, isNull);
      expect(result.summary, 'Reset 2 exhausted levels');
    });

    test('says nothing was exhausted when resetCount is 0 and no level was named', () {
      final result = ResetZoneResultPayload.fromJson(const {
        'deployId': 'grid-1',
        'level': -1,
        'resetCount': 0,
        'timestamp': 1735689600000,
      });
      expect(result.summary, 'No levels were exhausted -- nothing to reset');
    });

    test('names the level when resetCount is 0 and one level was targeted', () {
      final result = ResetZoneResultPayload.fromJson(const {
        'deployId': 'grid-1',
        'level': 3,
        'resetCount': 0,
        'timestamp': 1735689600000,
      });
      expect(result.level, 3);
      expect(result.summary, 'Level 3 was not exhausted -- nothing to reset');
    });

    test('singular phrasing for exactly one level reset', () {
      final result = ResetZoneResultPayload.fromJson(const {
        'deployId': 'grid-1',
        'level': 3,
        'resetCount': 1,
        'timestamp': 1735689600000,
      });
      expect(result.summary, 'Reset 1 exhausted level');
    });
  });
}
