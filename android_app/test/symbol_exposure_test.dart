import 'package:android_app/core/models/symbol_exposure.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SymbolExposureEntry.fromJson', () {
    test('parses every field', () {
      final entry = SymbolExposureEntry.fromJson(const {
        'symbol': 'EURUSD',
        'openLots': 0.3,
        'pendingLots': 0.0,
        'activeRiskUsd': 120.0,
      });
      expect(entry.symbol, 'EURUSD');
      expect(entry.openLots, 0.3);
      expect(entry.pendingLots, 0.0);
      expect(entry.activeRiskUsd, 120.0);
    });
  });

  group('SymbolExposurePayload', () {
    test('forSymbol looks up case-insensitively', () {
      final payload = SymbolExposurePayload.fromJson(const {
        'entries': [
          {'symbol': 'EURUSD', 'openLots': 0.3, 'pendingLots': 0.0, 'activeRiskUsd': 120.0},
          {'symbol': 'XAUUSD', 'openLots': 0.1, 'pendingLots': 0.0, 'activeRiskUsd': 50.0},
        ],
        'timestamp': 1700000000000,
      });

      expect(payload.entries, hasLength(2));
      expect(payload.forSymbol('eurusd')?.openLots, 0.3);
      expect(payload.forSymbol('XAUUSD')?.activeRiskUsd, 50.0);
      expect(payload.forSymbol('GBPUSD'), isNull);
    });

    test('fromJson tolerates a missing/malformed entries list', () {
      final payload = SymbolExposurePayload.fromJson(const {'timestamp': 1});
      expect(payload.entries, isEmpty);
    });
  });
}
