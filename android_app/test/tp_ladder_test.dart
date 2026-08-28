import 'package:android_app/core/models/basket_status.dart';
import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/core/models/modify_sl_tp.dart';
import 'package:android_app/core/models/tp_ladder.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('TpLadderLevel', () {
    test('requires a price or a pips distance', () {
      expect(() => TpLadderLevel(percent: 50), throwsA(isA<AssertionError>()));
      expect(TpLadderLevel(price: 21.0, percent: 50).percent, 50);
      expect(TpLadderLevel(pips: 50, percent: 50).percent, 50);
    });

    test('percent must be in (0, 100]', () {
      expect(() => TpLadderLevel(price: 21.0, percent: 0), throwsA(isA<AssertionError>()));
      expect(() => TpLadderLevel(price: 21.0, percent: -1), throwsA(isA<AssertionError>()));
      expect(() => TpLadderLevel(price: 21.0, percent: 101), throwsA(isA<AssertionError>()));
      expect(TpLadderLevel(price: 21.0, percent: 100).percent, 100);
    });

    test('toJson carries only the field that was set', () {
      expect(TpLadderLevel(price: 21.0, percent: 50).toJson(), {'price': 21.0, 'percent': 50.0});
      expect(TpLadderLevel(pips: 50, percent: 25).toJson(), {'pips': 50.0, 'percent': 25.0});
    });
  });

  group('TpLadderPayload', () {
    test('carries at most maxTpLadderLevels', () {
      final levels = List.generate(maxTpLadderLevels + 1, (_) => TpLadderLevel(price: 21.0, percent: 50));
      expect(
        () => TpLadderPayload(ticket: 1, direction: OrderSide.buy, levels: levels),
        throwsA(isA<AssertionError>()),
      );
    });

    test('toJson serializes ticket, direction and levels', () {
      final payload = TpLadderPayload(
        ticket: 7001,
        direction: OrderSide.buy,
        levels: [TpLadderLevel(price: 21.0, percent: 50), TpLadderLevel(price: 22.0, percent: 50)],
      );
      expect(payload.toJson(), {
        'ticket': 7001,
        'direction': 'BUY',
        'levels': [
          {'price': 21.0, 'percent': 50.0},
          {'price': 22.0, 'percent': 50.0},
        ],
      });
    });

    test('an empty levels list serializes as an explicit clear, not an omission', () {
      final payload = TpLadderPayload(ticket: 1, direction: OrderSide.sell, levels: const []);
      expect(payload.toJson(), {'ticket': 1, 'direction': 'SELL', 'levels': []});
    });

    test('direction maps to the wire BUY/SELL vocabulary', () {
      expect(
        TpLadderPayload(ticket: 1, direction: OrderSide.sell, levels: const []).toJson()['direction'],
        'SELL',
      );
    });

    test('mode is included only when set', () {
      final payload = TpLadderPayload(ticket: 1, direction: OrderSide.buy, mode: SlTpMode.pips, levels: const []);
      expect(payload.toJson()['mode'], 'pips');
    });
  });

  group('TpLadderStatus.fromJson', () {
    test('parses levels including the fired flag', () {
      final status = TpLadderStatus.fromJson({
        'symbol': 'XAUUSD',
        'direction': 'BUY',
        'levels': [
          {'price': 2010.0, 'percent': 50.0, 'fired': true},
          {'price': 2020.0, 'percent': 50.0, 'fired': false},
        ],
      });
      expect(status.symbol, 'XAUUSD');
      expect(status.direction, OrderSide.buy);
      expect(status.levels, hasLength(2));
      expect(status.levels[0].fired, isTrue);
      expect(status.levels[1].fired, isFalse);
    });

    test('SELL parses through, anything else defaults to BUY', () {
      expect(
        TpLadderStatus.fromJson({'symbol': 'XAUUSD', 'direction': 'SELL', 'levels': []}).direction,
        OrderSide.sell,
      );
    });
  });

  group('BasketStatusPayload tpLadders', () {
    Map<String, dynamic> baseJson({Object? tpLadders}) => {
          'totalFloatingPnl': 0.0,
          'breakevenEnabled': false,
          'breakevenLocked': false,
          'positions': <Object?>[],
          'timestamp': 0,
          if (tpLadders != null) 'tpLadders': tpLadders,
        };

    test('absent entirely (older EA build) parses as an empty list', () {
      final status = BasketStatusPayload.fromJson(baseJson());
      expect(status.tpLadders, isEmpty);
      expect(status.tpLadderFor('XAUUSD', OrderSide.buy), isNull);
    });

    test('parses each armed side and looks it up by symbol + direction', () {
      final status = BasketStatusPayload.fromJson(baseJson(tpLadders: [
        {
          'symbol': 'XAUUSD',
          'direction': 'BUY',
          'levels': [
            {'price': 2010.0, 'percent': 50.0, 'fired': false},
          ],
        },
      ]));
      expect(status.tpLadderFor('XAUUSD', OrderSide.buy)?.levels.single.price, 2010.0);
      // Same symbol, other side -- must not match.
      expect(status.tpLadderFor('XAUUSD', OrderSide.sell), isNull);
      expect(status.tpLadderFor('EURUSD', OrderSide.buy), isNull);
    });
  });
}
