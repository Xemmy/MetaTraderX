import 'package:android_app/core/models/equity_history.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('EquityHistory', () {
    test('starts empty and reports no change', () {
      expect(EquityHistory.empty.isEmpty, isTrue);
      expect(EquityHistory.empty.values, isEmpty);
      expect(EquityHistory.empty.change, isNull);
    });

    test('appends oldest-first', () {
      final history = EquityHistory.empty.append(100, 1).append(110, 2).append(105, 3);
      expect(history.values, [100, 110, 105]);
    });

    test('reports change across the retained window', () {
      expect(EquityHistory.empty.append(100, 1).append(90, 2).change, -10);
      expect(EquityHistory.empty.append(100, 1).append(140, 2).change, 40);
    });

    test('a single reading is not a trend', () {
      expect(EquityHistory.empty.append(100, 1).change, isNull);
    });

    test('drops the oldest once full, keeping exactly capacity', () {
      var history = EquityHistory.empty;
      for (var i = 0; i < EquityHistory.capacity + 40; i++) {
        history = history.append(i.toDouble(), i);
      }
      expect(history.values.length, EquityHistory.capacity);
      // The newest survived, the oldest did not.
      expect(history.values.last, (EquityHistory.capacity + 39).toDouble());
      expect(history.values.first, 40.0);
    });

    test('ignores a repeat of the same reading at the same instant', () {
      // ACCOUNT_INFO repeats on a timer whether or not anything moved;
      // letting duplicates in would spend the whole window on a still market.
      final once = EquityHistory.empty.append(100, 5);
      final twice = once.append(100, 5);
      expect(twice.values, [100]);
      expect(twice, same(once));
    });

    test('ignores an unchanged reading that arrived at a different time', () {
      // The real shape of the duplicate this guard exists for: the caller
      // stamps every append with DateTime.now(), so a still market delivers
      // the same equity under a fresh timestamp every ~30s. Requiring the
      // timestamps to match too made the guard dead code.
      final once = EquityHistory.empty.append(100, 5);
      expect(once.append(100, 6).values, [100]);
      expect(once.append(100, 6), same(once));
    });

    test('a still market cannot crowd real history out of the window', () {
      var history = EquityHistory.empty.append(100, 0);
      for (var i = 1; i < EquityHistory.capacity * 2; i++) {
        history = history.append(100, i);
      }
      expect(history.values, [100]);
      // The move that finally arrives lands next to the reading it moved from,
      // rather than at the end of a window full of identical samples.
      expect(history.append(101, 9999).values, [100, 101]);
    });

    test('rejects a non-finite reading rather than poisoning the curve', () {
      final history = EquityHistory.empty.append(100, 1);
      expect(history.append(double.nan, 2).values, [100]);
      expect(history.append(double.infinity, 3).values, [100]);
    });

    test('does not mutate the instance it was appended to', () {
      final first = EquityHistory.empty.append(100, 1);
      first.append(200, 2);
      expect(first.values, [100]);
    });
  });
}
