import 'package:android_app/core/utils/risk_calculator.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('capLotsToRemainingDrawdown', () {
    test('leaves a trade that fits the budget untouched', () {
      // $10k account, 3% budget left = $300. A $120 risk fits.
      final r = capLotsToRemainingDrawdown(
        requestedLots: 0.30,
        riskUsdForRequestedLots: 120,
        accountValue: 10000,
        remainingDrawdownPercent: 3,
      );
      expect(r.wasTrimmed, isFalse);
      expect(r.lots, 0.30);
      expect(r.budgetUsd, closeTo(300, 1e-9));
    });

    test('shrinks a trade that would exceed the budget', () {
      // $300 budget, $600 requested risk -> half the size.
      final r = capLotsToRemainingDrawdown(
        requestedLots: 0.30,
        riskUsdForRequestedLots: 600,
        accountValue: 10000,
        remainingDrawdownPercent: 3,
      );
      expect(r.wasTrimmed, isTrue);
      expect(r.lots, closeTo(0.15, 1e-9));
      expect(r.riskUsd, closeTo(300, 1e-6));
    });

    test('floors to the lot step rather than rounding up past the budget', () {
      // Exact fit would be 0.1666..; rounding up to 0.17 would re-breach the
      // budget this cap exists to respect, so it must land on 0.16.
      final r = capLotsToRemainingDrawdown(
        requestedLots: 0.50,
        riskUsdForRequestedLots: 900,
        accountValue: 10000,
        remainingDrawdownPercent: 3,
      );
      expect(r.wasTrimmed, isTrue);
      expect(r.lots, closeTo(0.16, 1e-9));
      expect(r.riskUsd, lessThanOrEqualTo(r.budgetUsd));
    });

    test('returns zero when nothing fits, rather than the broker minimum', () {
      // $5 of budget against a $600 request floors below 0.01 -- there is no
      // sendable size, and sending the minimum anyway would breach the cap.
      final r = capLotsToRemainingDrawdown(
        requestedLots: 0.30,
        riskUsdForRequestedLots: 600,
        accountValue: 10000,
        remainingDrawdownPercent: 0.05,
      );
      expect(r.wasTrimmed, isTrue);
      expect(r.lots, 0);
    });

    test('fails open when the budget is unknown', () {
      // No regime snapshot yet, or a stale one for another symbol. An
      // unknown budget is not evidence of an exhausted one.
      final r = capLotsToRemainingDrawdown(
        requestedLots: 0.30,
        riskUsdForRequestedLots: 9999,
        accountValue: 10000,
        remainingDrawdownPercent: null,
      );
      expect(r.wasTrimmed, isFalse);
      expect(r.lots, 0.30);
    });

    test('fails open on a missing account value or a zero-risk request', () {
      expect(
        capLotsToRemainingDrawdown(
          requestedLots: 0.30,
          riskUsdForRequestedLots: 100,
          accountValue: 0,
          remainingDrawdownPercent: 3,
        ).wasTrimmed,
        isFalse,
      );
      expect(
        capLotsToRemainingDrawdown(
          requestedLots: 0.30,
          riskUsdForRequestedLots: 0,
          accountValue: 10000,
          remainingDrawdownPercent: 3,
        ).wasTrimmed,
        isFalse,
      );
    });

    test('honours a broker lot step coarser than 0.01', () {
      final r = capLotsToRemainingDrawdown(
        requestedLots: 1.00,
        riskUsdForRequestedLots: 1000,
        accountValue: 10000,
        remainingDrawdownPercent: 3.5,
        lotStep: 0.1,
        minLot: 0.1,
      );
      expect(r.lots, closeTo(0.3, 1e-9));
    });
  });
}
