import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/core/models/trade_intent.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('TradeIntentPayload.fromJson', () {
    test('parses the plan\'s own worked example', () {
      final json = {
        'trades': [
          {'symbolText': 'gold', 'symbolGuess': 'XAUUSD', 'side': 'SELL'},
          {'symbolText': 'eurusd', 'symbolGuess': 'EURUSD', 'side': 'SELL'},
          {'symbolText': 'audusd', 'symbolGuess': 'AUDUSD', 'side': 'SELL'},
          {'symbolText': 'usdjpy', 'symbolGuess': 'USDJPY', 'side': 'BUY'},
        ],
        'risk': {'kind': 'percent', 'value': 2},
        'riskScope': 'perTrade',
      };
      final intent = TradeIntentPayload.fromJson(json);
      expect(intent.trades, hasLength(4));
      expect(intent.trades[0].side, OrderSide.sell);
      expect(intent.trades[3].side, OrderSide.buy);
      expect(intent.riskKind, TradeIntentRiskKind.percent);
      expect(intent.riskValue, 2);
      expect(intent.riskScope, TradeIntentRiskScope.perTrade);
      expect(intent.currency, isNull);
      expect(intent.unresolved, isEmpty);
    });

    test('parses a money risk expression', () {
      final intent = TradeIntentPayload.fromJson({
        'trades': [
          {'symbolText': 'gold', 'symbolGuess': 'XAUUSD', 'side': 'BUY'},
        ],
        'risk': {'kind': 'money', 'value': 500},
        'riskScope': 'total',
        'currency': 'EUR',
      });
      expect(intent.riskKind, TradeIntentRiskKind.money);
      expect(intent.riskValue, 500);
      expect(intent.riskScope, TradeIntentRiskScope.total);
      expect(intent.currency, 'EUR');
    });

    test('parses unresolved phrases and notes', () {
      final intent = TradeIntentPayload.fromJson({
        'trades': [
          {'symbolText': 'gold', 'symbolGuess': 'XAUUSD', 'side': 'BUY'},
        ],
        'risk': {'kind': 'percent', 'value': 1},
        'riskScope': 'perTrade',
        'unresolved': ['the loonie'],
        'notes': 'trader also mentioned a stop but none was extracted',
      });
      expect(intent.unresolved, ['the loonie']);
      expect(intent.notes, 'trader also mentioned a stop but none was extracted');
    });

    test('defaults missing trades/risk to empty/zero rather than throwing', () {
      final intent = TradeIntentPayload.fromJson(const {});
      expect(intent.trades, isEmpty);
      expect(intent.riskValue, 0);
      expect(intent.riskKind, TradeIntentRiskKind.percent);
      expect(intent.riskScope, TradeIntentRiskScope.perTrade);
    });
  });
}
