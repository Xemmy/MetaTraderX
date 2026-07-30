import 'package:android_app/core/models/emergency_halt.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('EmergencyHaltStatus.fromJson', () {
    test('parses every field from a well-formed EMERGENCY_HALT payload', () {
      final status = EmergencyHaltStatus.fromJson({
        'reason': 'MAX_DRAWDOWN',
        'equity': 8500.0,
        'peakEquity': 10000.0,
        'drawdownPercent': 15.0,
        'maxDrawdownPercent': 15.0,
        'timestamp': 1700000000000,
      });

      expect(status.reason, 'MAX_DRAWDOWN');
      expect(status.equity, 8500.0);
      expect(status.peakEquity, 10000.0);
      expect(status.drawdownPercent, 15.0);
      expect(status.maxDrawdownPercent, 15.0);
      expect(status.timestamp, 1700000000000);
    });

    test('falls back to safe defaults for a malformed/empty payload rather than throwing', () {
      final status = EmergencyHaltStatus.fromJson(const {});

      expect(status.reason, 'MAX_DRAWDOWN');
      expect(status.equity, 0);
      expect(status.peakEquity, 0);
      expect(status.drawdownPercent, 0);
      expect(status.maxDrawdownPercent, 0);
      expect(status.timestamp, 0);
    });
  });
}
