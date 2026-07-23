import 'package:android_app/core/utils/price_points_converter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('pointsBetween', () {
    test('computes a positive points distance regardless of direction', () {
      expect(pointsBetween(priceA: 1.10000, priceB: 1.10200, point: 0.00001), closeTo(200, 1e-6));
      expect(pointsBetween(priceA: 1.10200, priceB: 1.10000, point: 0.00001), closeTo(200, 1e-6));
    });

    test('works for 3-decimal pairs (e.g. USDJPY-style point size)', () {
      expect(pointsBetween(priceA: 150.000, priceB: 150.300, point: 0.001), closeTo(300, 1e-6));
    });

    test('rejects a non-positive point size', () {
      expect(() => pointsBetween(priceA: 1.1, priceB: 1.2, point: 0), throwsArgumentError);
    });
  });

  group('priceFromPoints', () {
    test('adds distance above the reference', () {
      final price = priceFromPoints(referencePrice: 1.10000, points: 200, point: 0.00001, above: true);
      expect(price, closeTo(1.10200, 1e-9));
    });

    test('subtracts distance below the reference', () {
      final price = priceFromPoints(referencePrice: 1.10000, points: 200, point: 0.00001, above: false);
      expect(price, closeTo(1.09800, 1e-9));
    });

    test('round-trips with pointsBetween', () {
      const reference = 150.123;
      const point = 0.001;
      final price = priceFromPoints(referencePrice: reference, points: 55, point: point, above: true);
      expect(pointsBetween(priceA: reference, priceB: price, point: point), closeTo(55, 1e-6));
    });

    test('rejects a non-positive point size', () {
      expect(() => priceFromPoints(referencePrice: 1.1, points: 10, point: -0.01, above: true), throwsArgumentError);
    });
  });
}
