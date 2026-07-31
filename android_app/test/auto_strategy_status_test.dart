import 'package:android_app/core/models/auto_strategy_status.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('AutoStrategyStatus.fromJson', () {
    test('parses every field from a well-formed AUTO_STRATEGY_STATUS payload', () {
      final status = AutoStrategyStatus.fromJson({
        'active': true,
        'timestamp': 1700000000000,
      });

      expect(status.active, isTrue);
      expect(status.timestamp, 1700000000000);
    });

    test('falls back to safe defaults for a malformed/empty payload rather than throwing', () {
      final status = AutoStrategyStatus.fromJson(const {});

      expect(status.active, isFalse);
      expect(status.timestamp, 0);
    });
  });
}
