import 'package:android_app/core/utils/symbol_breakeven_calculator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('symbolCloseBuffer -- one term dominates per asset class', () {
    test('flatFloor wins on a small, tight-spread position', () {
      final buffer = symbolCloseBuffer(
        spread: 0.0001,
        tickValue: 1,
        tickSize: 0.0001,
        legs: const [SymbolLegSnapshot(openPrice: 100, volume: 0.01)],
        flatFloor: 2.0,
        spreadMult: 1,
        pctOfPrice: 0.0001,
      );
      // spreadCost = 0.0001*10000*0.01*1 = 0.01
      // pctCost    = (100*0.01)*0.0001*10000 = 1.0
      // Neither clears the floor.
      expect(buffer, closeTo(2.0, 1e-9));
    });

    test('the spread term wins on a wide-spread instrument (gold-like)', () {
      final buffer = symbolCloseBuffer(
        spread: 0.30,
        tickValue: 1,
        tickSize: 0.01,
        legs: const [SymbolLegSnapshot(openPrice: 2000, volume: 1.0)],
        flatFloor: 2.0,
        spreadMult: 3,
        pctOfPrice: 0.0001,
      );
      // moneyPerPrice = 1/0.01 = 100
      // spreadCost = 0.30*100*1.0*3 = 90
      // pctCost    = 2000*1.0*0.0001*100 = 20
      expect(buffer, closeTo(90.0, 1e-9));
    });

    test('the pct term wins when the quoted spread is misleadingly tight (crypto-like)', () {
      final buffer = symbolCloseBuffer(
        spread: 1.0,
        tickValue: 1,
        tickSize: 0.01,
        legs: const [SymbolLegSnapshot(openPrice: 50000, volume: 0.1)],
        flatFloor: 2.0,
        spreadMult: 3,
        pctOfPrice: 0.002,
      );
      // moneyPerPrice = 100
      // spreadCost = 1.0*100*0.1*3 = 30
      // pctCost    = 50000*0.1*0.002*100 = 1000
      expect(buffer, closeTo(1000.0, 1e-9));
    });
  });

  group('symbolCloseBuffer -- multi-leg weighting', () {
    test('sums volume-weighted price across every leg, not just one', () {
      // If this wrongly used only the last leg's openPrice*volume (10*2=20)
      // rather than the sum across both (20*1 + 10*2 = 40), pctCost would
      // read 2.0 instead of 4.0 -- distinguishable by this exact case.
      final buffer = symbolCloseBuffer(
        spread: 0,
        tickValue: 1,
        tickSize: 1,
        legs: const [
          SymbolLegSnapshot(openPrice: 20, volume: 1.0),
          SymbolLegSnapshot(openPrice: 10, volume: 2.0),
        ],
        flatFloor: 0.5,
        spreadMult: 1,
        pctOfPrice: 0.1,
      );
      expect(buffer, closeTo(4.0, 1e-9));
    });

    test('skips a zero-or-negative-volume leg rather than corrupting the sum', () {
      final buffer = symbolCloseBuffer(
        spread: 0,
        tickValue: 1,
        tickSize: 1,
        legs: const [
          SymbolLegSnapshot(openPrice: 100, volume: 0),
          SymbolLegSnapshot(openPrice: 20, volume: 1.0),
        ],
        flatFloor: 0.5,
        spreadMult: 1,
        pctOfPrice: 0.1,
      );
      // Only the second leg counts: 20*1.0*0.1 = 2.0.
      expect(buffer, closeTo(2.0, 1e-9));
    });
  });

  group('symbolCloseBuffer -- safe fallback to flatFloor, never to 0', () {
    test('no legs at all', () {
      final buffer = symbolCloseBuffer(
        spread: 0.5,
        tickValue: 1,
        tickSize: 0.01,
        legs: const [],
        flatFloor: 3.0,
        spreadMult: 3,
        pctOfPrice: 0.001,
      );
      expect(buffer, 3.0);
    });

    test('every leg has zero volume', () {
      final buffer = symbolCloseBuffer(
        spread: 0.5,
        tickValue: 1,
        tickSize: 0.01,
        legs: const [SymbolLegSnapshot(openPrice: 2000, volume: 0)],
        flatFloor: 3.0,
        spreadMult: 3,
        pctOfPrice: 0.001,
      );
      expect(buffer, 3.0);
    });

    test('tickValue is unreadable (0)', () {
      final buffer = symbolCloseBuffer(
        spread: 0.5,
        tickValue: 0,
        tickSize: 0.01,
        legs: const [SymbolLegSnapshot(openPrice: 2000, volume: 1.0)],
        flatFloor: 3.0,
        spreadMult: 3,
        pctOfPrice: 0.001,
      );
      expect(buffer, 3.0);
    });

    test('tickSize is unreadable (0)', () {
      final buffer = symbolCloseBuffer(
        spread: 0.5,
        tickValue: 1,
        tickSize: 0,
        legs: const [SymbolLegSnapshot(openPrice: 2000, volume: 1.0)],
        flatFloor: 3.0,
        spreadMult: 3,
        pctOfPrice: 0.001,
      );
      expect(buffer, 3.0);
    });
  });

  group('symbolShouldClose', () {
    test('fires exactly at the boundary, net == buffer', () {
      expect(symbolShouldClose(net: 10.0, buffer: 10.0), isTrue);
    });

    test('does not fire just short of the buffer', () {
      expect(symbolShouldClose(net: 9.99, buffer: 10.0), isFalse);
    });

    test('fires once past the buffer', () {
      expect(symbolShouldClose(net: 10.01, buffer: 10.0), isTrue);
    });
  });
}
