import 'package:android_app/core/models/basket_status.dart';
import 'package:android_app/core/models/modify_sl_tp.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ModifySlTpPayload.toJson', () {
    test('ticket scope omits orderId/pips fields', () {
      final payload = ModifySlTpPayload(ticket: 123, sl: 1.2345, tp: 1.2400);
      expect(payload.toJson(), {'ticket': 123, 'sl': 1.2345, 'tp': 1.2400});
    });

    test('orderId scope omits ticket/pips fields', () {
      final payload = ModifySlTpPayload(orderId: 'grid-1', sl: 1.2345);
      expect(payload.toJson(), {'orderId': 'grid-1', 'sl': 1.2345});
    });

    test('account-wide scope (no ticket/orderId) sends slPips/tpPips', () {
      final payload = ModifySlTpPayload(slPips: 20, tpPips: 40);
      expect(payload.toJson(), {'slPips': 20.0, 'tpPips': 40.0});
    });

    test('ticket and orderId are mutually exclusive', () {
      expect(() => ModifySlTpPayload(ticket: 1, orderId: 'g'), throwsA(isA<AssertionError>()));
    });
  });

  group('BasketPosition.fromJson sl/tp', () {
    Map<String, dynamic> baseJson({double sl = 0, double tp = 0}) => {
          'ticket': 1,
          'orderId': 'grid-1',
          'tranche': 'Grid-L0',
          'symbol': 'EURUSD',
          'floatingPnl': 0.0,
          'swap': 0.0,
          'commission': 0.0,
          'sl': sl,
          'tp': tp,
        };

    test('a zero stop is parsed as unset (null)', () {
      final position = BasketPosition.fromJson(baseJson());
      expect(position.sl, isNull);
      expect(position.tp, isNull);
    });

    test('a non-zero stop is parsed through', () {
      final position = BasketPosition.fromJson(baseJson(sl: 1.0980, tp: 1.1040));
      expect(position.sl, 1.0980);
      expect(position.tp, 1.1040);
    });

    test('missing sl/tp fields default to null', () {
      final json = baseJson()..remove('sl')..remove('tp');
      final position = BasketPosition.fromJson(json);
      expect(position.sl, isNull);
      expect(position.tp, isNull);
    });
  });
}
