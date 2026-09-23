import 'package:android_app/core/models/emergency_halt.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Safety Lockout wire types', () {
    test('EMERGENCY_HALT and SAFETY_LOCKOUT_CLEARED resolve to their enum values', () {
      // These strings are produced verbatim by BridgeEA.mq5's
      // SendEmergencyHalt/SendSafetyLockoutCleared and listed in
      // vps_bridge/src/schemas/types.ts -- a typo here silently strands the
      // Safety Lockout banner, since an unmatched type is dropped.
      expect(MessageType.fromWireValue('EMERGENCY_HALT'), MessageType.emergencyHalt);
      expect(MessageType.fromWireValue('SAFETY_LOCKOUT_CLEARED'), MessageType.safetyLockoutCleared);
    });
  });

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

  group('SafetyLockoutResetInfo.fromJson', () {
    test('parses the previous and new peak equity', () {
      final info = SafetyLockoutResetInfo.fromJson({
        'equity': 8200.0,
        'peakEquity': 8200.0,
        'previousPeakEquity': 10000.0,
        'maxDrawdownPercent': 20.0,
        'timestamp': 1700000000000,
      });

      expect(info.equity, 8200.0);
      expect(info.peakEquity, 8200.0);
      expect(info.previousPeakEquity, 10000.0);
      expect(info.timestamp, 1700000000000);
    });

    test('previousPeakEquity is null against an EA build older than the field', () {
      final info = SafetyLockoutResetInfo.fromJson({
        'equity': 8200.0,
        'peakEquity': 8200.0,
        'maxDrawdownPercent': 20.0,
        'timestamp': 1700000000000,
      });

      expect(info.previousPeakEquity, isNull);
    });
  });
}
