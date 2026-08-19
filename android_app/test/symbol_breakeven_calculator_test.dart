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

  group('symbolCloseBuffer -- the real basket that prompted the arm-time preview', () {
    test('0.1% of notional dwarfs the flat floor a trader would assume', () {
      // A BTCUSDm basket: 1.69 lots at a weighted average entry of 63,016.82,
      // on a symbol where tickValue/tickSize = 1.0 money per price unit.
      // The trader read the $2.00 flatFloor as "the buffer" and expected a
      // basket showing +$21.45 to have fired long ago.
      final buffer = symbolCloseBuffer(
        spread: 12.0,
        tickValue: 0.01,
        tickSize: 0.01,
        legs: const [SymbolLegSnapshot(openPrice: 63016.82, volume: 1.69)],
        flatFloor: 2.00,
        spreadMult: 3.0,
        pctOfPrice: 0.001,
      );
      // moneyPerPrice = 0.01/0.01 = 1
      // spreadCost = 12 * 1 * 1.69 * 3   =  60.84
      // pctCost    = (63016.82*1.69) * 0.001 * 1 = 106.4984
      expect(buffer, closeTo(106.4984258, 1e-6));
      // And the basket was nowhere near it, which is the answer to
      // "it didn't work".
      expect(symbolShouldClose(net: 21.45, buffer: buffer), isFalse);
    });
  });

  group('symbolCloseBufferPreview -- a figure or nothing, never a wrong one', () {
    const btcLegs = [SymbolLegSnapshot(openPrice: 63016.82, volume: 1.69)];

    test('reproduces symbolCloseBuffer when every input is present', () {
      final preview = symbolCloseBufferPreview(
        spread: 12.0,
        tickValue: 0.01,
        tickSize: 0.01,
        legs: btcLegs,
        flatFloor: 2.00,
        spreadMult: 3.0,
        pctOfPrice: 0.001,
      );
      expect(preview, isNotNull);
      expect(preview!, closeTo(106.4984258, 1e-6));
    });

    test('returns null when the EA does not report its buffer settings', () {
      // The load-bearing case: falling back to symbolCloseBuffer's own
      // flatFloor here would print the SMALLEST term as the threshold, which
      // is the exact misreading this preview exists to correct.
      expect(
        symbolCloseBufferPreview(
          spread: 12.0,
          tickValue: 0.01,
          tickSize: 0.01,
          legs: btcLegs,
          flatFloor: null,
          spreadMult: null,
          pctOfPrice: null,
        ),
        isNull,
      );
    });

    test('returns null when only one default is missing', () {
      expect(
        symbolCloseBufferPreview(
          spread: 12.0,
          tickValue: 0.01,
          tickSize: 0.01,
          legs: btcLegs,
          flatFloor: 2.00,
          spreadMult: 3.0,
          pctOfPrice: null,
        ),
        isNull,
      );
    });

    test('returns null when the symbol tick meta has not streamed yet', () {
      expect(
        symbolCloseBufferPreview(
          spread: 12.0,
          tickValue: null,
          tickSize: null,
          legs: btcLegs,
          flatFloor: 2.00,
          spreadMult: 3.0,
          pctOfPrice: 0.001,
        ),
        isNull,
      );
    });

    test('returns null on an unusable tickSize rather than falling back', () {
      expect(
        symbolCloseBufferPreview(
          spread: 12.0,
          tickValue: 0.01,
          tickSize: 0,
          legs: btcLegs,
          flatFloor: 2.00,
          spreadMult: 3.0,
          pctOfPrice: 0.001,
        ),
        isNull,
      );
    });

    test('returns null when no spread is known', () {
      expect(
        symbolCloseBufferPreview(
          spread: null,
          tickValue: 0.01,
          tickSize: 0.01,
          legs: btcLegs,
          flatFloor: 2.00,
          spreadMult: 3.0,
          pctOfPrice: 0.001,
        ),
        isNull,
      );
    });

    test('a zero spread is fine -- the pct term still gives an honest figure', () {
      final preview = symbolCloseBufferPreview(
        spread: 0,
        tickValue: 0.01,
        tickSize: 0.01,
        legs: btcLegs,
        flatFloor: 2.00,
        spreadMult: 3.0,
        pctOfPrice: 0.001,
      );
      expect(preview, closeTo(106.4984258, 1e-6));
    });

    test('returns null when no leg reports a usable volume', () {
      expect(
        symbolCloseBufferPreview(
          spread: 12.0,
          tickValue: 0.01,
          tickSize: 0.01,
          legs: const [SymbolLegSnapshot(openPrice: 63016.82, volume: 0)],
          flatFloor: 2.00,
          spreadMult: 3.0,
          pctOfPrice: 0.001,
        ),
        isNull,
      );
    });

    test('returns null on an empty leg list', () {
      expect(
        symbolCloseBufferPreview(
          spread: 12.0,
          tickValue: 0.01,
          tickSize: 0.01,
          legs: const [],
          flatFloor: 2.00,
          spreadMult: 3.0,
          pctOfPrice: 0.001,
        ),
        isNull,
      );
    });
  });

  group('symbolBreakevenArmLost -- name the disagreement, stay quiet otherwise', () {
    test('warns when the arm was asked for, the EA is not running it, and positions remain', () {
      expect(
        symbolBreakevenArmLost(intendedArmed: true, eaReportsArmed: false, hasOpenPositions: true),
        isTrue,
      );
    });

    test('stays quiet on the normal one-shot fire, which leaves nothing open', () {
      // This is the discriminator. Without the positions clause, every
      // successful fire would be reported as a failure.
      expect(
        symbolBreakevenArmLost(intendedArmed: true, eaReportsArmed: false, hasOpenPositions: false),
        isFalse,
      );
    });

    test('stays quiet while the EA is running the arm', () {
      expect(
        symbolBreakevenArmLost(intendedArmed: true, eaReportsArmed: true, hasOpenPositions: true),
        isFalse,
      );
    });

    test('stays quiet when nothing was ever asked for', () {
      expect(
        symbolBreakevenArmLost(intendedArmed: false, eaReportsArmed: false, hasOpenPositions: true),
        isFalse,
      );
    });
  });

  group('pruneSymbolBreakevenIntent', () {
    test('drops a symbol the EA is not arming that has nothing open -- the rule fired', () {
      expect(
        pruneSymbolBreakevenIntent(
          intent: {'BTCUSDm', 'XAUUSDm'},
          eaArmedSymbols: {'XAUUSDm'},
          symbolsWithPositions: {'XAUUSDm'},
        ),
        {'XAUUSDm'},
      );
    });

    test('keeps a symbol whose positions are still open -- the arm was lost, not spent', () {
      expect(
        pruneSymbolBreakevenIntent(
          intent: {'BTCUSDm'},
          eaArmedSymbols: const {},
          symbolsWithPositions: {'BTCUSDm'},
        ),
        {'BTCUSDm'},
      );
    });

    test('keeps a symbol the EA is arming even with no positions reported yet', () {
      expect(
        pruneSymbolBreakevenIntent(
          intent: {'BTCUSDm'},
          eaArmedSymbols: {'BTCUSDm'},
          symbolsWithPositions: const {},
        ),
        {'BTCUSDm'},
      );
    });

    test('returns the same instance when nothing was dropped', () {
      final intent = {'BTCUSDm'};
      expect(
        identical(
          pruneSymbolBreakevenIntent(
            intent: intent,
            eaArmedSymbols: {'BTCUSDm'},
            symbolsWithPositions: const {},
          ),
          intent,
        ),
        isTrue,
      );
    });

    test('an empty intent set stays empty', () {
      expect(
        pruneSymbolBreakevenIntent(
          intent: const {},
          eaArmedSymbols: {'BTCUSDm'},
          symbolsWithPositions: {'BTCUSDm'},
        ),
        isEmpty,
      );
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
