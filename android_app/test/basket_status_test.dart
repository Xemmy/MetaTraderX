import 'package:android_app/core/models/basket_status.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('BasketPosition.fromJson', () {
    test('parses all fields and identifies a Runner leg', () {
      final position = BasketPosition.fromJson({
        'ticket': 123,
        'orderId': 'abc',
        'tranche': 'C-Runner',
        'symbol': 'EURUSD',
        'floatingPnl': 12.5,
        'swap': -0.3,
        'commission': -1.0,
      });

      expect(position.ticket, 123);
      expect(position.tranche, 'C-Runner');
      expect(position.isRunner, isTrue);
    });

    test('a non-Runner leg is not identified as a Runner', () {
      final position = BasketPosition.fromJson({
        'ticket': 1,
        'orderId': 'x',
        'tranche': 'A-Scalp',
        'symbol': 'EURUSD',
        'floatingPnl': 1.0,
        'swap': 0.0,
        'commission': 0.0,
      });
      expect(position.isRunner, isFalse);
    });
  });

  group('BasketStatusPayload.fromJson', () {
    test('parses aggregate fields and the positions list', () {
      final payload = BasketStatusPayload.fromJson({
        'totalFloatingPnl': 42.0,
        'breakevenEnabled': true,
        'breakevenLocked': false,
        'positions': [
          {
            'ticket': 1,
            'orderId': 'x',
            'tranche': 'C-Runner',
            'symbol': 'EURUSD',
            'floatingPnl': 10.0,
            'swap': 0.0,
            'commission': 0.0,
          },
        ],
        'timestamp': 1700000000000,
      });

      expect(payload.totalFloatingPnl, 42.0);
      expect(payload.breakevenEnabled, isTrue);
      expect(payload.breakevenLocked, isFalse);
      expect(payload.positions, hasLength(1));
      expect(payload.positions.single.isRunner, isTrue);
    });

    test('defaults to an empty positions list when absent or malformed', () {
      final payload = BasketStatusPayload.fromJson({
        'totalFloatingPnl': 0.0,
        'breakevenEnabled': false,
        'breakevenLocked': false,
        'timestamp': 1700000000000,
      });
      expect(payload.positions, isEmpty);
    });
  });
}
