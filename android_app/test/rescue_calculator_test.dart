import 'package:flutter_test/flutter_test.dart';
import 'package:android_app/core/utils/rescue_calculator.dart';

/// These pin the arithmetic that decides whether a hedge is safe to open.
/// The MQL5 in mt5_ea/RescueHedge.mqh is the mirror of this file and has no
/// test harness of its own, so a failure here means the EA is wrong too.
void main() {
  group('maxHedgeVolume - the anti-reversal ceiling (G1)', () {
    test('a full-freeze hedge matches the host exactly', () {
      expect(
        maxHedgeVolume(
          hostRemaining: 0.5,
          liveHedge: 0,
          inFlight: 0,
          hedgeRatio: 1.0,
          volumeMin: 0.01,
          volumeStep: 0.01,
        ),
        closeTo(0.5, 1e-9),
      );
    });

    test('never exceeds the host, even when the ratio asks for more', () {
      // A ratio above 1.0 must be clamped, not honoured: a hedge larger than
      // the position it protects leaves the pair net-REVERSED, which is a
      // directional bet the trader never placed.
      final volume = maxHedgeVolume(
        hostRemaining: 0.5,
        liveHedge: 0,
        inFlight: 0,
        hedgeRatio: 2.0,
        volumeMin: 0.01,
        volumeStep: 0.01,
      );
      expect(volume, lessThanOrEqualTo(0.5));
      expect(volume, closeTo(0.5, 1e-9));
    });

    test('counts volume already in flight, so an async double-submit cannot slip past', () {
      // This is the race the ceiling exists for: the first hedge has been
      // submitted but not confirmed, so it is invisible to a naive
      // live-positions check. 0.3 live + 0.2 in flight already fills a 0.5
      // host, leaving no headroom at all.
      expect(
        maxHedgeVolume(
          hostRemaining: 0.5,
          liveHedge: 0.3,
          inFlight: 0.2,
          hedgeRatio: 1.0,
          volumeMin: 0.01,
          volumeStep: 0.01,
        ),
        0,
      );
    });

    test('fills only the remaining headroom when a hedge is already partly open', () {
      expect(
        maxHedgeVolume(
          hostRemaining: 0.5,
          liveHedge: 0.2,
          inFlight: 0,
          hedgeRatio: 1.0,
          volumeMin: 0.01,
          volumeStep: 0.01,
        ),
        closeTo(0.3, 1e-9),
      );
    });

    test('returns 0, NOT the broker minimum, when the host is too small to hedge', () {
      // The critical divergence from ScaleOutAll's Error 4756 fallback,
      // which rounds a sub-minimum close UP to SYMBOL_VOLUME_MIN. Doing that
      // here would open a 0.10 hedge against a 0.05 host -- breaching the
      // ceiling and flipping the pair net-short. Refusing is correct.
      expect(
        maxHedgeVolume(
          hostRemaining: 0.05,
          liveHedge: 0,
          inFlight: 0,
          hedgeRatio: 1.0,
          volumeMin: 0.10,
          volumeStep: 0.01,
        ),
        0,
      );
    });

    test('a partial ratio that rounds below the minimum also refuses rather than rounding up', () {
      // 0.5 * 0.05 = 0.025, which is under a 0.10 minimum.
      expect(
        maxHedgeVolume(
          hostRemaining: 0.5,
          liveHedge: 0,
          inFlight: 0,
          hedgeRatio: 0.05,
          volumeMin: 0.10,
          volumeStep: 0.01,
        ),
        0,
      );
    });

    test('a vanished host yields no hedge', () {
      expect(
        maxHedgeVolume(
          hostRemaining: 0,
          liveHedge: 0,
          inFlight: 0,
          hedgeRatio: 1.0,
          volumeMin: 0.01,
          volumeStep: 0.01,
        ),
        0,
      );
    });

    test('rounds DOWN to the broker step, never up', () {
      // 0.37 on a 0.1 step must become 0.3, not 0.4 -- rounding up is how a
      // hedge ends up larger than the thing it protects.
      expect(
        maxHedgeVolume(
          hostRemaining: 0.37,
          liveHedge: 0,
          inFlight: 0,
          hedgeRatio: 1.0,
          volumeMin: 0.1,
          volumeStep: 0.1,
        ),
        closeTo(0.3, 1e-9),
      );
    });
  });

  group('hedgeTrimLots - the host shrank under us (G7)', () {
    test('no trim while the hedge is within the ceiling', () {
      expect(hedgeTrimLots(hostRemaining: 0.5, liveHedge: 0.5, volumeStep: 0.01), 0);
      expect(hedgeTrimLots(hostRemaining: 0.5, liveHedge: 0.3, volumeStep: 0.01), 0);
    });

    test('trims the excess when the trader partial-closed the host by hand', () {
      // Host was 0.5 and fully hedged; the trader closed 0.3 of it in the
      // terminal. The pair is now net-SHORT 0.3 through no act of the EA's,
      // and must be trimmed rather than merely logged.
      expect(hedgeTrimLots(hostRemaining: 0.2, liveHedge: 0.5, volumeStep: 0.01), closeTo(0.3, 1e-9));
    });

    test('nothing to trim when no hedge is live', () {
      expect(hedgeTrimLots(hostRemaining: 0.2, liveHedge: 0, volumeStep: 0.01), 0);
    });
  });

  group('hedgeStopPrice - every hedge carries a stop (G3)', () {
    test("a BUY hedge's stop sits below its entry", () {
      final sl = hedgeStopPrice(entry: 4000, slPips: 60, hedgeIsBuy: true, pipSize: 0.1);
      expect(sl, lessThan(4000));
      expect(sl, closeTo(3994, 1e-9));
    });

    test("a SELL hedge's stop sits above its entry", () {
      final sl = hedgeStopPrice(entry: 4000, slPips: 60, hedgeIsBuy: false, pipSize: 0.1);
      expect(sl, greaterThan(4000));
      expect(sl, closeTo(4006, 1e-9));
    });

    test('a negative pip distance still lands on the correct side', () {
      // A distance, not a price -- so even a nonsense sign cannot put the
      // stop on the wrong side of the entry.
      expect(hedgeStopPrice(entry: 4000, slPips: -60, hedgeIsBuy: true, pipSize: 0.1), lessThan(4000));
      expect(hedgeStopPrice(entry: 4000, slPips: -60, hedgeIsBuy: false, pipSize: 0.1), greaterThan(4000));
    });
  });

  group('rescueNet - what the exit and the abort both judge', () {
    test('includes realized banked profit, not just what is floating', () {
      // The whole mechanism: banked profit from closed hedge legs is what
      // pays down the host's still-floating loss. Judging on floating alone
      // would never see progress.
      expect(
        rescueNet(bankedProfit: 75, hostFloating: -120, hedgeFloating: 0),
        closeTo(-45, 1e-9),
      );
    });

    test('a fully frozen pair nets to roughly what it was frozen at', () {
      expect(
        rescueNet(bankedProfit: 0, hostFloating: -280, hedgeFloating: 80),
        closeTo(-200, 1e-9),
      );
    });
  });

  group('shouldClose / shouldAbort', () {
    test('closes once net reaches a flat target', () {
      expect(shouldClose(net: 0, netTarget: 0), isTrue);
      expect(shouldClose(net: 0.01, netTarget: 0), isTrue);
      expect(shouldClose(net: -0.01, netTarget: 0), isFalse);
    });

    test('honours a negative target -- "get me out at -50 instead of -200"', () {
      expect(shouldClose(net: -50, netTarget: -50), isTrue);
      expect(shouldClose(net: -60, netTarget: -50), isFalse);
    });

    test('an abort limit of 0 means NO automatic abort at all', () {
      // 0 opts all the way out -- the EA's shipped default is 50, not 0,
      // but explicitly passing 0 is still how a trader says "I am the only
      // stop" and the UI is responsible for saying which applies.
      expect(shouldAbort(net: -100000, abortLossMoney: 0), isFalse);
    });

    test('trips once the combined loss reaches the configured limit', () {
      expect(shouldAbort(net: -300, abortLossMoney: 300), isTrue);
      expect(shouldAbort(net: -299, abortLossMoney: 300), isFalse);
    });
  });

  group('clampRescueConfig - the EA re-clamps whatever the schema let through', () {
    test('never lets the hedge ratio exceed 1.0', () {
      expect(clampRescueConfig(hedgeRatio: 5.0).hedgeRatio, 1.0);
      expect(clampRescueConfig(hedgeRatio: 0.0).hedgeRatio, 0.01);
    });

    test('never lets the stop distance reach zero', () {
      expect(clampRescueConfig(hedgeSlPips: 0).hedgeSlPips, 1.0);
      expect(clampRescueConfig(hedgeSlPips: -50).hedgeSlPips, 1.0);
    });

    test('clamps cycles to the ceiling', () {
      expect(clampRescueConfig(maxCycles: 999, maxCyclesCeiling: 10).maxCycles, 10);
      expect(clampRescueConfig(maxCycles: 0, maxCyclesCeiling: 10).maxCycles, 1);
    });

    test('leaves a negative net target alone', () {
      expect(clampRescueConfig(netTargetMoney: -50).netTargetMoney, -50);
    });

    test('reports whether the trader is the only stop', () {
      // The mirrored default is non-zero (50), matching the EA's shipped
      // InpRescueMaxLossMoney -- explicitly asking for 0 is what turns
      // automatic abort off, not the default.
      expect(clampRescueConfig().hasAutomaticAbort, isTrue);
      expect(clampRescueConfig().abortLossMoney, 50);
      expect(clampRescueConfig(abortLossMoney: 0).hasAutomaticAbort, isFalse);
      expect(clampRescueConfig(abortLossMoney: 300).hasAutomaticAbort, isTrue);
    });
  });
}
