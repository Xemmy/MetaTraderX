import 'package:android_app/core/utils/profit_cycle_calculator.dart';
import 'package:flutter_test/flutter_test.dart';

/// These pin the arithmetic that decides how much of a losing position a
/// scalp's profit buys back. The MQL5 in mt5_ea/ProfitCycle.mqh is the
/// mirror of this file and has no test harness of its own, so a failure here
/// means the EA is wrong too.
void main() {
  ShaveOutcome shave({
    double profit = 10,
    double buffer = 0,
    double ratio = 0.8,
    double volume = 1.0,
    double loss = 100,
    double volumeMin = 0.01,
    double volumeStep = 0.01,
  }) =>
      computeShave(
        realizedScalpProfit: profit,
        creditBuffer: buffer,
        reinvestmentRatio: ratio,
        targetVolume: volume,
        floatingLoss: loss,
        volumeMin: volumeMin,
        volumeStep: volumeStep,
      );

  group('computeShave - the whole engine, in one formula', () {
    test('the worked example from the file header', () {
      // 1.00 lot floating -100, a +10 scalp at 80%: 8 available buys 0.08
      // lots, realizing -8. Account +2, position 8% smaller.
      final r = shave();
      expect(r.cashForShave, closeTo(8, 1e-9));
      expect(r.reservedToEquity, closeTo(2, 1e-9));
      expect(r.shaveVolume, closeTo(0.08, 1e-9));
      expect(r.lossRealized, closeTo(8, 1e-9));
      expect(r.buffered, isFalse);
    });

    test('the account really is ahead by the withheld share', () {
      // The point of the whole exercise: the scalp funds the realized loss,
      // and what is left over is a genuine gain rather than a paper one.
      final r = shave();
      expect(10 - r.lossRealized, closeTo(r.reservedToEquity, 1e-9));
    });

    test('shaving scales with how deep the loss is', () {
      // The same 8 buys twice as many lots against half the loss, because
      // each lot carries half as much loss to realize.
      expect(shave(loss: 50).shaveVolume, closeTo(0.16, 1e-9));
      expect(shave(loss: 200).shaveVolume, closeTo(0.04, 1e-9));
    });

    test('rounds DOWN to the broker step, never up', () {
      // Rounding up would realize more loss than the scalp paid for, which
      // turns an amortization into a withdrawal from equity.
      // 1.00 * 8.7/100 = 0.087, which must become 0.08 on a 0.01 step.
      final r = shave(profit: 10.875);
      expect(r.cashForShave, closeTo(8.7, 1e-9));
      expect(r.shaveVolume, closeTo(0.08, 1e-9));
      expect(r.lossRealized, lessThan(r.cashForShave));
    });

    test('carries the rounding remainder instead of dropping it', () {
      // 8.7 available, 8.0 spent -- the 0.7 must survive, or a little cash
      // leaks away on every single shave.
      final r = shave(profit: 10.875);
      expect(r.creditBufferAfter, closeTo(0.7, 1e-9));
    });
  });

  group('the credit buffer must not decay', () {
    test('the reserve is taken ONCE per scalp, not again off buffered cash', () {
      // The bug this guards. Buffering pre-ratio cash and re-multiplying
      // gives (10 + 8) * 0.8 = 14.40; the honest figure is 8 + 10*0.8 =
      // 16.00. The difference is the 20% reserve being taken twice off the
      // same money.
      final r = shave(profit: 10, buffer: 8);
      expect(r.cashForShave, closeTo(16.0, 1e-9));
      expect(r.cashForShave, isNot(closeTo(14.4, 1e-9)));
    });

    test('a buffered round then a spending one, end to end', () {
      // 1.00 lot floating -100. A +1 scalp buys 0.008 lots, under the step,
      // so it banks 0.80. The next +1 scalp must have 1.60 available.
      final first = shave(profit: 1, volume: 1.0, loss: 100);
      expect(first.buffered, isTrue);
      expect(first.creditBufferAfter, closeTo(0.8, 1e-9));

      final second = shave(profit: 1, buffer: first.creditBufferAfter, volume: 1.0, loss: 100);
      expect(second.cashForShave, closeTo(1.6, 1e-9), reason: '2 x (1 * 0.8), undecayed');
      // Re-multiplying the buffer would give (1 + 0.8) * 0.8 = 1.44, and the
      // trader would be quietly short 0.16 of their own scalp profit.
      expect(second.cashForShave, isNot(closeTo(1.44, 1e-9)));

      // 1.00 * 1.6/100 = 0.016 lots, which floors to 0.01 and realizes 1.00.
      expect(second.shaveVolume, closeTo(0.01, 1e-9));
      expect(second.lossRealized, closeTo(1.0, 1e-9));
      expect(second.creditBufferAfter, closeTo(0.6, 1e-9));

      // Nothing vanished: two scalps of 1.00 went to 0.40 equity, 1.00 of
      // realized loss, and 0.60 still carried.
      expect(first.reservedToEquity + second.reservedToEquity, closeTo(0.4, 1e-9));
      expect(second.lossRealized + second.creditBufferAfter, closeTo(1.6, 1e-9));
    });
  });

  group('the buffer rule - sub-minimum cash waits rather than over-closing', () {
    test('banks the cash when it does not buy a whole lot step', () {
      // 1.00 * 0.8/1000 = 0.0008 lots, under a 0.01 minimum.
      final r = shave(profit: 1, loss: 1000);
      expect(r.buffered, isTrue);
      expect(r.shaveVolume, 0);
      expect(r.lossRealized, 0);
      expect(r.creditBufferAfter, closeTo(0.8, 1e-9));
    });

    test('never rounds a sub-minimum shave UP to the broker minimum', () {
      // ScaleOutAll's round-up fallback is deliberately not reused: closing
      // the minimum anyway would realize more loss than the scalp funded.
      final r = shave(profit: 1, loss: 1000, volumeMin: 0.10, volumeStep: 0.01);
      expect(r.shaveVolume, 0);
      expect(r.buffered, isTrue);
    });

    test('a position that has swung into profit is not shaveable', () {
      // Nothing to amortize. The cash waits rather than closing a winner
      // the trader never asked us to close.
      final r = shave(loss: 0);
      expect(r.buffered, isTrue);
      expect(r.shaveVolume, 0);
      expect(r.creditBufferAfter, closeTo(8, 1e-9));
    });

    test('a vanished position shaves nothing', () {
      expect(shave(volume: 0).shaveVolume, 0);
    });
  });

  group('the final-close rule - a position never reaches 0.00 lots', () {
    test('closes the whole remainder once the cash covers it', () {
      // Without this the last sub-minimum stub is unshaveable forever and
      // the cycle runs on something it can never clear.
      final r = shave(profit: 100, volume: 0.01, loss: 1.0, volumeMin: 0.01);
      expect(r.isFinalClose, isTrue);
      expect(r.shaveVolume, closeTo(0.01, 1e-9));
      expect(r.lossRealized, closeTo(1.0, 1e-9));
    });

    test('does NOT fire when the cash falls short of the remainder', () {
      // Closing it anyway would realize more loss than the scalps funded,
      // which is the trader paying out of equity without being asked.
      final r = shave(profit: 1, volume: 0.01, loss: 50, volumeMin: 0.01);
      expect(r.isFinalClose, isFalse);
      expect(r.buffered, isTrue);
    });

    test('leaves no negative buffer behind', () {
      final r = shave(profit: 100, volume: 0.01, loss: 1.0, volumeMin: 0.01);
      expect(r.creditBufferAfter, greaterThanOrEqualTo(0));
    });
  });

  group('netCashEffect - the number this feature is judged by', () {
    test('is negative when the scalps have lost more than they shaved', () {
      // The state the UI must not dress up as progress: shaved volume keeps
      // climbing off the winning scalps while the account goes backwards.
      expect(netCashEffect(scalpPnlCumulative: -30, lossRealized: 20), closeTo(-50, 1e-9));
    });

    test('is the withheld share when every scalp won', () {
      // 100 banked, 80 of it converted into realized loss -> 20 kept.
      expect(netCashEffect(scalpPnlCumulative: 100, lossRealized: 80), closeTo(20, 1e-9));
    });
  });

  group('shouldAbortCycle', () {
    test('a limit of 0 means NO automatic abort at all', () {
      expect(shouldAbortCycle(scalpPnlCumulative: -100000, maxScalpLossMoney: 0), isFalse);
    });

    test('trips once cumulative scalp P&L reaches the limit', () {
      expect(shouldAbortCycle(scalpPnlCumulative: -50, maxScalpLossMoney: 50), isTrue);
      expect(shouldAbortCycle(scalpPnlCumulative: -49.99, maxScalpLossMoney: 50), isFalse);
    });

    test('counts losing scalps, which is the entire point of it', () {
      // If only wins were tracked the limit could never trip.
      expect(shouldAbortCycle(scalpPnlCumulative: -60, maxScalpLossMoney: 50), isTrue);
    });
  });

  group('clampProfitCycleConfig - the EA re-clamps whatever the schema let through', () {
    test('never lets the reinvestment ratio reach 1.0', () {
      // Reinvesting everything leaves nothing behind a losing streak.
      expect(clampProfitCycleConfig(reinvestmentRatio: 1.0).reinvestmentRatio, kPcMaxReinvestRatio);
      expect(clampProfitCycleConfig(reinvestmentRatio: 0.0).reinvestmentRatio, kPcMinReinvestRatio);
    });

    test('reports the withheld share as its own figure', () {
      expect(clampProfitCycleConfig(reinvestmentRatio: 0.8).equityBufferRatio, closeTo(0.2, 1e-9));
    });

    test('keeps 0 as a valid loss limit -- it is how the abort is turned off', () {
      expect(clampProfitCycleConfig(maxScalpLossMoney: 0).maxScalpLossMoney, 0);
      expect(clampProfitCycleConfig(maxScalpLossMoney: 0).hasAutomaticAbort, isFalse);
      expect(clampProfitCycleConfig().hasAutomaticAbort, isTrue);
    });

    test('clamps the grid, volume and TP multiples', () {
      expect(clampProfitCycleConfig(atrGridMult: 99).atrGridMult, kPcMaxAtrGridMult);
      expect(clampProfitCycleConfig(scalpVolume: 0).scalpVolume, kPcMinScalpVolume);
      expect(clampProfitCycleConfig(tpAtrMult: 99).tpAtrMult, kPcMaxTpAtrMult);
      expect(clampProfitCycleConfig(tpAtrMult: 0).tpAtrMult, kPcMinTpAtrMult);
    });
  });
}
