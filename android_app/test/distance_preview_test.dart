import 'package:android_app/core/models/symbol_info.dart';
import 'package:android_app/core/models/tick.dart';
import 'package:android_app/core/utils/distance_preview.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const gold = PreviewSymbol(name: 'XAUUSD', digits: 2, point: 0.01, pipSize: 0.01, price: 2650);
  const eurusd = PreviewSymbol(name: 'EURUSD', digits: 5, point: 0.00001, pipSize: 0.0001, price: 1.085);

  group('describeDistance', () {
    test('turns pips into a price distance with the price above and below', () {
      expect(
        describeDistance(value: 20, unit: PreviewUnit.pips, symbol: eurusd),
        '20 pips = 0.00200 of price on EURUSD. From 1.08500: 1.08700 above, 1.08300 below.',
      );
    });

    test('points use the raw point, not the pip', () {
      expect(
        describeDistance(value: 200, unit: PreviewUnit.points, symbol: eurusd),
        startsWith('200 points = 0.00200 of price on EURUSD.'),
      );
    });

    test('price units are used as typed', () {
      expect(
        describeDistance(value: 7.5, unit: PreviewUnit.price, symbol: gold),
        '7.5 price units = 7.50 of price on XAUUSD. From 2650.00: 2657.50 above, 2642.50 below.',
      );
    });

    test('drops the price clause when no tick has arrived', () {
      const noPrice = PreviewSymbol(name: 'XAUUSD', digits: 2, point: 0.01, pipSize: 0.01);
      expect(
        describeDistance(value: 5, unit: PreviewUnit.pips, symbol: noPrice),
        '5 pips = 0.05 of price on XAUUSD.',
      );
    });

    test('says nothing for empty, zero, negative or unknown-symbol input', () {
      expect(describeDistance(value: null, unit: PreviewUnit.pips, symbol: gold), isNull);
      expect(describeDistance(value: 0, unit: PreviewUnit.pips, symbol: gold), isNull);
      expect(describeDistance(value: -3, unit: PreviewUnit.pips, symbol: gold), isNull);
      expect(describeDistance(value: 5, unit: PreviewUnit.pips, symbol: null), isNull);
    });
  });

  group('pickPreviewSymbol', () {
    test('returns null when nothing is known', () {
      expect(
        pickPreviewSymbol(positionSymbols: const [], infoFor: (_) => null, tickFor: (_) => null),
        isNull,
      );
    });

    test('uses the mid of the latest tick for a chart symbol', () {
      const tick = TickPayload(symbol: 'XAUUSD', bid: 2649, ask: 2651, spreadPoints: 200, timestamp: 1);
      final picked = pickPreviewSymbol(
        positionSymbols: const [],
        infoFor: (_) => null,
        tickFor: (_) => null,
        chartInfo: _info('XAUUSD', 2, 0.01),
        chartTick: tick,
      );
      expect(picked?.price, 2650);
      expect(picked?.pipSize, 0.01);
    });
  });
}

SymbolInfo _info(String name, int digits, double point) => SymbolInfo(
      name: name,
      digits: digits,
      point: point,
      tickValue: 1,
      tickSize: point,
      volumeMin: 0.01,
      volumeMax: 100,
      volumeStep: 0.01,
      spreadPoints: 20,
      contractSize: 100,
    );
