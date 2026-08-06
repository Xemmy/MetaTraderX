import 'package:flutter_test/flutter_test.dart';
import 'package:android_app/core/utils/grid_modify_calculator.dart';

/// The app-side mirror of vps_bridge's checkGridModifyRisk. The figure it
/// produces is the one the sheet shows and the one the bridge decides on, so
/// the cases here deliberately match gridModifyRiskGuard.test.ts.
void main() {
  // 1 unit of price distance = 1 USD per lot, so each expectation below is
  // just |entry - stop| * volume.
  const tickValue = 1.0;
  const tickSize = 1.0;

  GridLegRisk open(double entry, double volume) =>
      GridLegRisk(isOpen: true, entryPrice: entry, volume: volume);
  GridLegRisk pending(double entry, double volume) =>
      GridLegRisk(isOpen: false, entryPrice: entry, volume: volume);

  test('sums open and pending legs against the new shared stop', () {
    final projection = projectGridRiskForNewStop(
      legs: [open(100, 1), open(98, 1), pending(96, 1), pending(94, 1), pending(92, 1)],
      currentOuterSl: 90,
      newOuterSl: 90,
      tickValue: tickValue,
      tickSize: tickSize,
      accountBalance: 10000,
    );

    expect(projection.projectedRiskUsd, closeTo(30, 1e-9));
    expect(projection.openLegCount, 2);
    expect(projection.pendingLegCount, 3);
    expect(projection.projectedRiskPercent, closeTo(0.3, 1e-9));
  });

  test('splits the projection so the already-open share is visible', () {
    // This split is what the sheet uses to show that a shared stop reaches
    // the filled legs -- the reading a trader is most likely to miss.
    final projection = projectGridRiskForNewStop(
      legs: [open(100, 1), open(98, 1), pending(96, 1)],
      currentOuterSl: 92,
      newOuterSl: 90,
      tickValue: tickValue,
      tickSize: tickSize,
    );

    expect(projection.openLegRiskUsd, closeTo(18, 1e-9)); // 10 + 8
    expect(projection.pendingLegRiskUsd, closeTo(6, 1e-9));
    expect(projection.projectedRiskUsd, closeTo(24, 1e-9));
  });

  test('widening the stop raises risk and reports the increase', () {
    final projection = projectGridRiskForNewStop(
      legs: [open(100, 1), pending(96, 1)],
      currentOuterSl: 95,
      newOuterSl: 90,
      tickValue: tickValue,
      tickSize: tickSize,
    );

    expect(projection.currentRiskUsd, closeTo(6, 1e-9)); // 5 + 1
    expect(projection.projectedRiskUsd, closeTo(16, 1e-9)); // 10 + 6
    expect(projection.deltaUsd, closeTo(10, 1e-9));
    expect(projection.increasesRisk, isTrue);
  });

  test('tightening the stop reports a reduction', () {
    final projection = projectGridRiskForNewStop(
      legs: [open(100, 1), pending(96, 1)],
      currentOuterSl: 90,
      newOuterSl: 95,
      tickValue: tickValue,
      tickSize: tickSize,
    );

    expect(projection.deltaUsd, lessThan(0));
    expect(projection.increasesRisk, isFalse);
  });

  test('reports no delta when the current stop is unknown', () {
    // Rather than inventing one -- a fabricated "before" figure would make a
    // neutral edit look like a change in either direction.
    final projection = projectGridRiskForNewStop(
      legs: [open(100, 1)],
      currentOuterSl: null,
      newOuterSl: 90,
      tickValue: tickValue,
      tickSize: tickSize,
    );

    expect(projection.projectedRiskUsd, closeTo(10, 1e-9));
    expect(projection.currentRiskUsd, closeTo(10, 1e-9));
    expect(projection.increasesRisk, isFalse);
  });

  test('leaves the percentage null when balance is unknown', () {
    final projection = projectGridRiskForNewStop(
      legs: [open(100, 1)],
      currentOuterSl: 95,
      newOuterSl: 90,
      tickValue: tickValue,
      tickSize: tickSize,
    );
    expect(projection.projectedRiskPercent, isNull);
    expect(projection.projectedRiskUsd, closeTo(10, 1e-9));
  });

  test('returns zero rather than throwing when inputs are not usable yet', () {
    // The sheet calls this on every keystroke, including before the symbol's
    // specs have arrived.
    expect(
      projectGridRiskForNewStop(
        legs: const [],
        currentOuterSl: 95,
        newOuterSl: 90,
        tickValue: tickValue,
        tickSize: tickSize,
      ).projectedRiskUsd,
      0,
    );
    expect(
      projectGridRiskForNewStop(
        legs: [open(100, 1)],
        currentOuterSl: 95,
        newOuterSl: 0,
        tickValue: tickValue,
        tickSize: tickSize,
      ).projectedRiskUsd,
      0,
    );
    expect(
      projectGridRiskForNewStop(
        legs: [open(100, 1)],
        currentOuterSl: 95,
        newOuterSl: 90,
        tickValue: tickValue,
        tickSize: 0,
      ).projectedRiskUsd,
      0,
    );
  });

  test('skips legs with no usable volume or entry price', () {
    final projection = projectGridRiskForNewStop(
      legs: [open(100, 1), open(0, 1), pending(96, 0)],
      currentOuterSl: 90,
      newOuterSl: 90,
      tickValue: tickValue,
      tickSize: tickSize,
    );

    expect(projection.projectedRiskUsd, closeTo(10, 1e-9));
    expect(projection.openLegCount, 1);
    expect(projection.pendingLegCount, 0);
  });

  test('scales by tick meta the same way the bridge does', () {
    // tickValue 10 per tickSize 0.5 => 20 USD per lot per unit of price.
    final projection = projectGridRiskForNewStop(
      legs: [pending(100, 2)],
      currentOuterSl: 99,
      newOuterSl: 99,
      tickValue: 10,
      tickSize: 0.5,
    );
    expect(projection.projectedRiskUsd, closeTo(40, 1e-9));
  });
}
