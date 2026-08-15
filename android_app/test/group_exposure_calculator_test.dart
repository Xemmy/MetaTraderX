import 'package:flutter_test/flutter_test.dart';
import 'package:android_app/core/models/basket_status.dart';
import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/core/models/symbol_info.dart';
import 'package:android_app/core/utils/group_exposure_calculator.dart';

void main() {
  // 1 unit of price distance = 1 USD per lot, matching
  // grid_modify_calculator_test.dart's convention -- each expectation below
  // is just |entry - stop| * volume.
  const symbolInfo = SymbolInfo(
    name: 'EURUSD',
    digits: 5,
    point: 1,
    tickValue: 1,
    tickSize: 1,
    volumeMin: 0.01,
    volumeMax: 100,
    volumeStep: 0.01,
    spreadPoints: 1,
    contractSize: 100000,
  );

  BasketPosition open({double? sl, double? tp, double entry = 100, double volume = 1}) {
    return BasketPosition(
      ticket: 1,
      orderId: 'g1',
      tranche: 'Grid-L1',
      symbol: 'EURUSD',
      floatingPnl: 0,
      swap: 0,
      commission: 0,
      sl: sl,
      tp: tp,
      direction: OrderSide.buy,
      volume: volume,
      openPrice: entry,
    );
  }

  PendingOrder pending({double? sl, double? tp, double price = 96, double volume = 1}) {
    return PendingOrder(
      ticket: 2,
      orderId: 'g1',
      tranche: 'Grid-L2',
      symbol: 'EURUSD',
      volume: volume,
      price: price,
      sl: sl,
      tp: tp,
      direction: OrderSide.buy,
    );
  }

  test('sums SL and TP across open positions only when there are no pending orders', () {
    final totals = computeGroupExposureTotals(
      positions: [open(entry: 100, sl: 90, tp: 120), open(entry: 98, sl: 90, tp: 118)],
      pendingOrders: const [],
      symbolInfo: symbolInfo,
    );

    expect(totals.slOpenUsd, closeTo(18, 1e-9)); // 10 + 8
    expect(totals.slWithPendingUsd, closeTo(18, 1e-9));
    expect(totals.tpOpenUsd, closeTo(40, 1e-9)); // 20 + 20
    expect(totals.tpWithPendingUsd, closeTo(40, 1e-9));
    expect(totals.hasPendingSl, isFalse);
    expect(totals.hasPendingTp, isFalse);
  });

  test('adding pending orders raises the with-pending total but not the open-only total', () {
    final totals = computeGroupExposureTotals(
      positions: [open(entry: 100, sl: 90, tp: 120)],
      pendingOrders: [pending(price: 96, sl: 90, tp: 116)],
      symbolInfo: symbolInfo,
    );

    expect(totals.slOpenUsd, closeTo(10, 1e-9));
    expect(totals.slWithPendingUsd, closeTo(16, 1e-9)); // 10 + 6
    expect(totals.tpOpenUsd, closeTo(20, 1e-9));
    expect(totals.tpWithPendingUsd, closeTo(40, 1e-9)); // 20 + 20
    expect(totals.hasOpenSl, isTrue);
    expect(totals.hasPendingSl, isTrue);
  });

  test('a fully-unfilled grid (no positions yet) reports pending-only totals', () {
    final totals = computeGroupExposureTotals(
      positions: const [],
      pendingOrders: [pending(price: 96, sl: 90, tp: 116), pending(price: 94, sl: 90, tp: 114)],
      symbolInfo: symbolInfo,
    );

    expect(totals.hasOpenSl, isFalse);
    expect(totals.slOpenUsd, 0);
    expect(totals.slWithPendingUsd, closeTo(10, 1e-9)); // 6 + 4
    expect(totals.hasOpenTp, isFalse);
    expect(totals.tpWithPendingUsd, closeTo(40, 1e-9)); // 20 + 20
  });

  test('legs without an SL/TP set are skipped, not treated as zero distance', () {
    final totals = computeGroupExposureTotals(
      positions: [open(entry: 100, sl: 90, tp: null), open(entry: 98, sl: null, tp: null)],
      pendingOrders: [pending(price: 96, sl: null, tp: null)],
      symbolInfo: symbolInfo,
    );

    expect(totals.slOpenUsd, closeTo(10, 1e-9));
    expect(totals.slWithPendingUsd, closeTo(10, 1e-9));
    expect(totals.hasOpenTp, isFalse);
    expect(totals.hasPendingTp, isFalse);
    expect(totals.tpWithPendingUsd, 0);
  });

  test('returns zero totals when the group has no legs at all', () {
    final totals = computeGroupExposureTotals(positions: const [], pendingOrders: const [], symbolInfo: symbolInfo);

    expect(totals.hasOpenSl, isFalse);
    expect(totals.hasPendingSl, isFalse);
    expect(totals.slWithPendingUsd, 0);
    expect(totals.tpWithPendingUsd, 0);
  });
}
