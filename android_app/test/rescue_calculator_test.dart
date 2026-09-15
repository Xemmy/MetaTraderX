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
      final sl = hedgeStopPrice(entry: 4000, slDistance: 6, hedgeIsBuy: true);
      expect(sl, lessThan(4000));
      expect(sl, closeTo(3994, 1e-9));
    });

    test("a SELL hedge's stop sits above its entry", () {
      final sl = hedgeStopPrice(entry: 4000, slDistance: 6, hedgeIsBuy: false);
      expect(sl, greaterThan(4000));
      expect(sl, closeTo(4006, 1e-9));
    });

    test('a negative distance still lands on the correct side', () {
      // A distance, not a price -- so even a nonsense sign cannot put the
      // stop on the wrong side of the entry.
      expect(hedgeStopPrice(entry: 4000, slDistance: -6, hedgeIsBuy: true), lessThan(4000));
      expect(hedgeStopPrice(entry: 4000, slDistance: -6, hedgeIsBuy: false), greaterThan(4000));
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

    test('measures the limit from where the rescue STARTED, not from flat', () {
      // The host was already at -200 when adopted. With the shipped 50
      // limit, the raw net (-200) would trip an absolute comparison on the
      // very first evaluation -- the bug this test pins. Only a further 50
      // of deterioration counts.
      expect(shouldAbort(net: -200, abortLossMoney: 50, baselineNet: -200), isFalse);
      expect(shouldAbort(net: -249, abortLossMoney: 50, baselineNet: -200), isFalse);
      expect(shouldAbort(net: -250, abortLossMoney: 50, baselineNet: -200), isTrue);
      expect(shouldAbort(net: -400, abortLossMoney: 50, baselineNet: -200), isTrue);
    });

    test('a rescue that improved on its baseline never aborts', () {
      expect(shouldAbort(net: -120, abortLossMoney: 50, baselineNet: -200), isFalse);
    });
  });

  group('fallbackHedgeSlDistance - when ATR cannot be read', () {
    // The property the whole function exists for. A fallback smaller than
    // the EA's own spread-multiple floor does not place a bad stop, it makes
    // RescueCheckHedgeSl refuse the submit -- so the rescue silently never
    // arms and the trader who asked for a hedge gets nothing.
    test('never returns a distance the EA would then refuse', () {
      const cases = <List<double>>[
        [1.08000, 1.08002], // EURUSD, tight
        [4000.00, 4000.35], // XAUUSD
        [104000.0, 104085.0], // BTCUSD, wide absolute spread
        [0.6500, 0.6503], // AUDUSD
        [150.25, 150.28], // USDJPY
      ];
      for (final [bid, ask] in cases) {
        final distance = fallbackHedgeSlDistance(bid: bid, ask: ask);
        expect(
          distance,
          greaterThanOrEqualTo((ask - bid) * 5.0),
          reason: 'bid $bid / ask $ask would be rejected as INVALID_STOPS',
        );
      }
    });

    test('scales with the instrument instead of being one tuned constant', () {
      // The bug this replaces: $15 is sane on gold and nothing on BTC.
      final gold = fallbackHedgeSlDistance(bid: 4000.00, ask: 4000.35);
      final btc = fallbackHedgeSlDistance(bid: 104000.0, ask: 104085.0);
      final euro = fallbackHedgeSlDistance(bid: 1.08000, ask: 1.08002);

      expect(btc, greaterThan(gold));
      expect(gold, greaterThan(euro));
      // And none of them is the flat last-resort figure.
      expect(gold, isNot(closeTo(15.0, 0.001)));
    });

    test('percent-of-price wins when the spread is tight', () {
      // 0.3% of 4000 = 12.00, against 5 x 0.35 = 1.75.
      expect(fallbackHedgeSlDistance(bid: 4000.00, ask: 4000.35), closeTo(12.0, 0.001));
    });

    test('spread-multiple wins when the spread is unusually wide', () {
      // 0.3% of 100 = 0.30, against 5 x 2.00 = 10.00. A widened session
      // spread must not leave the stop inside it.
      expect(fallbackHedgeSlDistance(bid: 100.0, ask: 102.0), closeTo(10.0, 0.001));
    });

    test('honours a non-default spread multiple', () {
      expect(fallbackHedgeSlDistance(bid: 100.0, ask: 102.0, minSlSpreadMult: 10), closeTo(20.0, 0.001));
    });

    test('falls through to the flat figure only when price and spread are both unreadable', () {
      expect(fallbackHedgeSlDistance(bid: 0, ask: 0), 15.0);
      expect(fallbackHedgeSlDistance(bid: 0, ask: 0, lastResort: 42), 42);
    });

    test('still scales off a one-sided quote', () {
      // Spread is unknown with only an ask, but price is not -- that is
      // still enough to beat a flat constant.
      expect(fallbackHedgeSlDistance(bid: 0, ask: 104000.0), closeTo(312.0, 0.001));
    });
  });

  group('clampRescueConfig - the EA re-clamps whatever the schema let through', () {
    test('never lets the hedge ratio exceed 1.0', () {
      expect(clampRescueConfig(hedgeRatio: 5.0).hedgeRatio, 1.0);
      expect(clampRescueConfig(hedgeRatio: 0.0).hedgeRatio, 0.01);
    });

    test('never lets the stop distance reach zero', () {
      expect(clampRescueConfig(hedgeSlDistance: 0).hedgeSlDistance, 0.01);
      expect(clampRescueConfig(hedgeSlDistance: -50).hedgeSlDistance, 0.01);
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

  group('shouldHarvestHedge - the inner ratchet, floor-protected', () {
    test('fires once the give-back off the peak is reached, above the floor', () {
      // Peaked at 100 (well above a 25 floor), gave back 30% (30) -> at 70.
      expect(
        shouldHarvestHedge(hedgeFloating: 70, hedgePeak: 100, harvestMoney: 25, giveBackPct: 30),
        isTrue,
      );
    });

    test('does not fire before the give-back is reached', () {
      expect(
        shouldHarvestHedge(hedgeFloating: 80, hedgePeak: 100, harvestMoney: 25, giveBackPct: 30),
        isFalse,
      );
    });

    test('THE FLOOR: a give-back that would land under harvestMoney does not fire', () {
      // The exact case the code comments describe: peaked at 80, a 35%
      // give-back is 28, which would land at 52 -- comfortably above a 25
      // floor, so this alone is not the floor case. Drop the peak instead:
      // peaked at 30, 35% give-back is 10.5, landing at 19.5 -- BELOW the 25
      // floor. The ratchet must not hand back more than the floor promised.
      expect(
        shouldHarvestHedge(hedgeFloating: 19.5, hedgePeak: 30, harvestMoney: 25, giveBackPct: 35),
        isFalse,
      );
    });

    test('the give-back magnitude is computed off the PEAK, not the current value', () {
      // Peak 40, 30% give-back = 12 -- computed off the peak, so it stays
      // fixed regardless of where price is now. Give back less than that
      // (peak - floating = 8 < 12): not reached yet.
      expect(
        shouldHarvestHedge(hedgeFloating: 32, hedgePeak: 40, harvestMoney: 25, giveBackPct: 30),
        isFalse,
      );
      // Give back exactly that 12 (peak - floating = 13 >= 12), landing at
      // 27 -- still above the 25 floor, so this now fires.
      expect(
        shouldHarvestHedge(hedgeFloating: 27, hedgePeak: 40, harvestMoney: 25, giveBackPct: 30),
        isTrue,
      );
    });

    test('0 for either harvestMoney or giveBackPct disables the ratchet entirely', () {
      // The pre-ratchet behaviour, preserved byte for byte: leave the
      // Chandelier trail as the only harvest timing.
      expect(
        shouldHarvestHedge(hedgeFloating: 1, hedgePeak: 1000, harvestMoney: 0, giveBackPct: 30),
        isFalse,
      );
      expect(
        shouldHarvestHedge(hedgeFloating: 1, hedgePeak: 1000, harvestMoney: 25, giveBackPct: 0),
        isFalse,
      );
    });

    test('a peak that never cleared the floor never arms', () {
      expect(
        shouldHarvestHedge(hedgeFloating: 5, hedgePeak: 20, harvestMoney: 25, giveBackPct: 10),
        isFalse,
      );
    });
  });

  group('shaveVolume - deleveraging, mirrors ProfitCycle.mqh\'s identical arithmetic', () {
    test('buys back the fraction of the host the cash can pay for', () {
      // 1.00 lot floating -100, 8 banked -> 0.08 lots.
      expect(
        shaveVolume(hostVolume: 1.0, hostFloating: -100, cash: 8, volumeMin: 0.01, volumeStep: 0.01),
        closeTo(0.08, 1e-9),
      );
    });

    test('holds the cash when the host is not losing', () {
      // Nobody asked for a winner to be closed.
      expect(
        shaveVolume(hostVolume: 1.0, hostFloating: 50, cash: 8, volumeMin: 0.01, volumeStep: 0.01),
        0,
      );
      expect(
        shaveVolume(hostVolume: 1.0, hostFloating: 0, cash: 8, volumeMin: 0.01, volumeStep: 0.01),
        0,
      );
    });

    test('holds the cash when it buys under one lot step (the BUFFER RULE)', () {
      // 1.00 * 1/1000 = 0.001 lots, under a 0.01 minimum -- must NOT round up.
      expect(
        shaveVolume(hostVolume: 1.0, hostFloating: -1000, cash: 1, volumeMin: 0.01, volumeStep: 0.01),
        0,
      );
    });

    test('holds when there is no cash or no position', () {
      expect(
        shaveVolume(hostVolume: 1.0, hostFloating: -100, cash: 0, volumeMin: 0.01, volumeStep: 0.01),
        0,
      );
      expect(
        shaveVolume(hostVolume: 0, hostFloating: -100, cash: 8, volumeMin: 0.01, volumeStep: 0.01),
        0,
      );
    });

    test('rounds DOWN to the broker step, never up', () {
      // 1.00 * 8.7/100 = 0.087, must floor to 0.08 on a 0.01 step.
      expect(
        shaveVolume(hostVolume: 1.0, hostFloating: -100, cash: 8.7, volumeMin: 0.01, volumeStep: 0.01),
        closeTo(0.08, 1e-9),
      );
    });

    test('THE FINAL-CLOSE RULE: retires the whole remainder once cash covers it', () {
      // A position never reaches 0.00 lots -- without this the last
      // sub-minimum stub is unshaveable forever.
      expect(
        shaveVolume(hostVolume: 0.01, hostFloating: -1.0, cash: 100, volumeMin: 0.01, volumeStep: 0.01),
        closeTo(0.01, 1e-9),
      );
    });

    test('does NOT fire the final-close rule when cash falls short of the remainder', () {
      // Closing anyway would realize more loss than the harvests funded.
      expect(
        shaveVolume(hostVolume: 0.01, hostFloating: -50, cash: 1, volumeMin: 0.01, volumeStep: 0.01),
        0,
      );
    });

    test('never returns more than the host holds', () {
      final vol = shaveVolume(
        hostVolume: 0.10,
        hostFloating: -10,
        cash: 1000,
        volumeMin: 0.01,
        volumeStep: 0.01,
      );
      expect(vol, lessThanOrEqualTo(0.10));
    });
  });

  group('shaveLossRealized', () {
    test('is the shave\'s proportional share of the floating loss', () {
      // 0.08 of 1.00 lots floating -100 -> -8 realized.
      expect(
        shaveLossRealized(hostVolume: 1.0, hostFloating: -100, shaveVol: 0.08),
        closeTo(8, 1e-9),
      );
    });

    test('is 0 when there is nothing to shave or nothing floating', () {
      expect(shaveLossRealized(hostVolume: 1.0, hostFloating: -100, shaveVol: 0), 0);
      expect(shaveLossRealized(hostVolume: 0, hostFloating: -100, shaveVol: 0.1), 0);
      expect(shaveLossRealized(hostVolume: 1.0, hostFloating: 50, shaveVol: 0.1), 0);
    });
  });

  group('rescueNet - widened for the host\'s own realized side', () {
    test('omitting realizedHostPnl reproduces the old signature exactly', () {
      // Regression guard: every call site that predates deleveraging must
      // keep working unchanged.
      expect(
        rescueNet(bankedProfit: 75, hostFloating: -120, hedgeFloating: 0),
        closeTo(-45, 1e-9),
      );
    });

    test('a shave moves net by roughly zero, not upward', () {
      // The bug this term fixes: closing part of the host removes floating
      // loss from hostFloating. Without realizedHostPnl counted back in, net
      // would jump upward by exactly the amount shaved and look like
      // progress nobody made. Host was -100, shave realizes -8 of it,
      // leaving -92 floating; net must land within a hair of where it was.
      final before = rescueNet(bankedProfit: 0, hostFloating: -100, hedgeFloating: 0);
      final after = rescueNet(
        bankedProfit: 0,
        hostFloating: -92,
        hedgeFloating: 0,
        realizedHostPnl: -8,
      );
      expect(after, closeTo(before, 1e-9));
    });
  });
}
