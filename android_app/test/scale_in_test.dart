import 'package:android_app/core/models/basket_status.dart';
import 'package:android_app/core/models/execute_order.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('BasketPosition direction/volume (Scale In prefill fields)', () {
    Map<String, dynamic> baseJson() => {
          'ticket': 42,
          'orderId': 'ord-1',
          'tranche': 'A-Scalp',
          'symbol': 'EURUSD',
          'floatingPnl': 1.5,
          'swap': -0.1,
          'commission': -0.2,
        };

    test('parses BUY/SELL and lot volume when present', () {
      final buy = BasketPosition.fromJson({...baseJson(), 'direction': 'BUY', 'volume': 0.03});
      expect(buy.direction, OrderSide.buy);
      expect(buy.volume, 0.03);

      final sell = BasketPosition.fromJson({...baseJson(), 'direction': 'SELL', 'volume': 1});
      expect(sell.direction, OrderSide.sell);
      expect(sell.volume, 1.0);
    });

    test('an older EA that omits the fields yields nulls (button hidden), not a crash', () {
      final position = BasketPosition.fromJson(baseJson());
      expect(position.direction, isNull);
      expect(position.volume, isNull);
    });

    test('an unrecognized direction string degrades to null rather than guessing a side', () {
      expect(BasketPosition.fromJson({...baseJson(), 'direction': 'LONG'}).direction, isNull);
    });
  });
}
