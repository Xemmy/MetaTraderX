import 'package:android_app/core/models/market_regime.dart';
import 'package:android_app/core/models/regime_history.dart';
import 'package:flutter_test/flutter_test.dart';

MarketRegimeStatus _status({
  String symbol = 'XAUUSD',
  MarketRegime regime = MarketRegime.ranging,
  RegimeDirection? direction,
  int timestamp = 0,
}) {
  return MarketRegimeStatus(
    symbol: symbol,
    regime: regime,
    adx: 0,
    atr: 0,
    smaSlopePips: 0,
    timestamp: timestamp,
    direction: direction,
  );
}

void main() {
  group('RegimeHistory', () {
    test('starts empty', () {
      expect(RegimeHistory.empty.isEmpty, isTrue);
      expect(RegimeHistory.empty.samples, isEmpty);
      expect(RegimeHistory.empty.symbol, isNull);
    });

    test('appends oldest-first and adopts the reading\'s symbol', () {
      final history = RegimeHistory.empty
          .append(_status(regime: MarketRegime.ranging, timestamp: 1))
          .append(_status(regime: MarketRegime.trending, timestamp: 2));

      expect(history.symbol, 'XAUUSD');
      expect(history.samples.map((s) => s.regime), [MarketRegime.ranging, MarketRegime.trending]);
      expect(history.samples.map((s) => s.timestampMs), [1, 2]);
    });

    test('carries direction through', () {
      final history = RegimeHistory.empty.append(_status(direction: RegimeDirection.up));
      expect(history.samples.single.direction, RegimeDirection.up);
    });

    test('resets when a different symbol reports', () {
      final history = RegimeHistory.empty
          .append(_status(symbol: 'XAUUSD', timestamp: 1))
          .append(_status(symbol: 'XAUUSD', timestamp: 2))
          .append(_status(symbol: 'EURUSD', timestamp: 3));

      expect(history.symbol, 'EURUSD');
      expect(history.samples, hasLength(1));
      expect(history.samples.single.timestampMs, 3);
    });

    test('drops the oldest once full, keeping exactly capacity', () {
      var history = RegimeHistory.empty;
      for (var i = 0; i < RegimeHistory.capacity + 15; i++) {
        history = history.append(_status(timestamp: i));
      }
      expect(history.samples.length, RegimeHistory.capacity);
      expect(history.samples.last.timestampMs, RegimeHistory.capacity + 14);
      expect(history.samples.first.timestampMs, 15);
    });

    test('does not mutate the instance it was appended to', () {
      final first = RegimeHistory.empty.append(_status(timestamp: 1));
      first.append(_status(timestamp: 2));
      expect(first.samples, hasLength(1));
    });
  });
}
