import 'package:android_app/core/models/basket_status.dart';
import 'package:android_app/core/models/execute_order.dart';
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

    test('combined money basis is sent only when set', () {
      final combined = ModifySlTpPayload(
        ticket: 7,
        applyToAll: true,
        direction: OrderSide.buy,
        mode: SlTpMode.money,
        slMoney: 500,
        moneyBasis: MoneyBasis.combined,
      );
      expect(combined.toJson()['moneyBasis'], 'combined');
      final perPosition = ModifySlTpPayload(ticket: 7, mode: SlTpMode.money, slMoney: 500);
      expect(perPosition.toJson().containsKey('moneyBasis'), isFalse);
    });

    test('combined money basis needs ticket + applyToAll + direction', () {
      expect(
        () => ModifySlTpPayload(ticket: 7, mode: SlTpMode.money, slMoney: 500, moneyBasis: MoneyBasis.combined),
        throwsA(isA<AssertionError>()),
      );
    });

    test('ticket and orderId are mutually exclusive', () {
      expect(() => ModifySlTpPayload(ticket: 1, orderId: 'g'), throwsA(isA<AssertionError>()));
    });

    test('applyToAll is not supported with orderId scope', () {
      expect(() => ModifySlTpPayload(orderId: 'g', applyToAll: true, sl: 1.0), throwsA(isA<AssertionError>()));
    });

    test('pips mode ticket scope with applyToAll batches by symbol', () {
      final payload = ModifySlTpPayload(ticket: 123, mode: SlTpMode.pips, applyToAll: true, sl: 20, tp: 40);
      expect(payload.toJson(), {'ticket': 123, 'mode': 'pips', 'applyToAll': true, 'sl': 20.0, 'tp': 40.0});
    });

    test('slMoneySide is sent only when set', () {
      final locked = ModifySlTpPayload(ticket: 1, mode: SlTpMode.money, slMoney: 100, slMoneySide: SlMoneySide.profit);
      expect(locked.toJson()['slMoneySide'], 'profit');
      final plain = ModifySlTpPayload(ticket: 1, mode: SlTpMode.money, slMoney: 100);
      expect(plain.toJson().containsKey('slMoneySide'), isFalse);
      expect(
        () => ModifySlTpPayload(ticket: 1, mode: SlTpMode.money, tpMoney: 100, slMoneySide: SlMoneySide.profit),
        throwsAssertionError,
      );
    });

    test('money mode sends slMoney/tpMoney and not sl/tp', () {
      final payload = ModifySlTpPayload(ticket: 123, mode: SlTpMode.money, applyToAll: true, slMoney: 50, tpMoney: 100);
      expect(payload.toJson(), {'ticket': 123, 'mode': 'money', 'applyToAll': true, 'slMoney': 50.0, 'tpMoney': 100.0});
    });

    test('price mode omits mode field only when explicitly set', () {
      final payload = ModifySlTpPayload(ticket: 123, mode: SlTpMode.price, sl: 1.2345);
      expect(payload.toJson(), {'ticket': 123, 'mode': 'price', 'sl': 1.2345});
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
      final json = baseJson()
        ..remove('sl')
        ..remove('tp');
      final position = BasketPosition.fromJson(json);
      expect(position.sl, isNull);
      expect(position.tp, isNull);
    });
  });

  group('BasketPosition.fromJson openPrice/currentPrice', () {
    test('parsed through when present', () {
      final position = BasketPosition.fromJson({
        'ticket': 1,
        'orderId': 'grid-1',
        'tranche': 'Grid-L0',
        'symbol': 'EURUSD',
        'floatingPnl': 0.0,
        'swap': 0.0,
        'commission': 0.0,
        'openPrice': 1.1000,
        'currentPrice': 1.1025,
      });
      expect(position.openPrice, 1.1000);
      expect(position.currentPrice, 1.1025);
    });

    test('absent (older EA build) defaults to null', () {
      final position = BasketPosition.fromJson({
        'ticket': 1,
        'orderId': 'grid-1',
        'tranche': 'Grid-L0',
        'symbol': 'EURUSD',
        'floatingPnl': 0.0,
        'swap': 0.0,
        'commission': 0.0,
      });
      expect(position.openPrice, isNull);
      expect(position.currentPrice, isNull);
    });
  });
}
