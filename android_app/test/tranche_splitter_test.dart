import 'package:android_app/core/utils/tranche_splitter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('TrancheSplitter.split', () {
    test('splits into 50/30/20 labeled tranches summing to the total', () {
      final breakdown = TrancheSplitter.split(totalLots: 1.0);

      expect(breakdown.tranches, hasLength(3));
      expect(breakdown.tranches[0].label, 'Scalp TP1');
      expect(breakdown.tranches[0].lots, 0.5);
      expect(breakdown.tranches[1].label, 'Structure TP2');
      expect(breakdown.tranches[1].lots, 0.3);
      expect(breakdown.tranches[2].label, 'Runner');
      expect(breakdown.tranches[2].lots, 0.2);
      expect(breakdown.isSplittable, isTrue);

      final sum = breakdown.tranches.fold<double>(0, (a, t) => a + t.lots);
      expect(sum, closeTo(1.0, 1e-9));
    });

    test('never over-allocates beyond totalLots when rounding drifts', () {
      // 0.07 * [0.5, 0.3, 0.2] = [0.035, 0.021, 0.014], each floors to
      // less than the next 0.01 step; the sum must still not exceed 0.07.
      final breakdown = TrancheSplitter.split(totalLots: 0.07);

      final sum = breakdown.tranches.fold<double>(0, (a, t) => a + t.lots);
      expect(sum, lessThanOrEqualTo(0.07));
    });

    test('flags a total too small to give every tranche the minimum lot', () {
      final breakdown = TrancheSplitter.split(totalLots: 0.02, minLot: 0.01);
      expect(breakdown.isSplittable, isFalse);
    });

    test('rejects malformed weight/label configuration', () {
      expect(
        () => TrancheSplitter.split(totalLots: 1.0, weights: [0.5, 0.5], labels: const ['a']),
        throwsArgumentError,
      );
      expect(
        () => TrancheSplitter.split(totalLots: 1.0, weights: const [0.5, 0.3], labels: const ['a', 'b']),
        throwsArgumentError,
      );
    });
  });
}
