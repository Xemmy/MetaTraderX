import 'package:android_app/core/utils/price_axis_mapper.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('PriceAxisMapper', () {
    const mapper = PriceAxisMapper(centerPrice: 1.1000, pixelsPerPip: 20, pipSize: 0.0001, viewportHeight: 800);

    test('centerPrice maps to the vertical midpoint', () {
      expect(mapper.yForPrice(1.1000), closeTo(400, 1e-9));
    });

    test('a higher price maps to a smaller Y (screen coordinates grow downward)', () {
      expect(mapper.yForPrice(1.1010), lessThan(mapper.yForPrice(1.1000)));
    });

    test('yForPrice and priceForY are inverses', () {
      final y = mapper.yForPrice(1.0950);
      expect(mapper.priceForY(y), closeTo(1.0950, 1e-9));
    });

    test('priceAfterDrag: dragging down (positive delta) lowers the price', () {
      final result = mapper.priceAfterDrag(1.1000, 20);
      expect(result, lessThan(1.1000));
      expect(result, closeTo(1.0999, 1e-9));
    });

    test('priceAfterDrag: dragging up (negative delta) raises the price', () {
      final result = mapper.priceAfterDrag(1.1000, -20);
      expect(result, greaterThan(1.1000));
      expect(result, closeTo(1.1001, 1e-9));
    });

    test('zooming in (larger pixelsPerPip) shrinks the price move for the same drag distance', () {
      const zoomedIn = PriceAxisMapper(centerPrice: 1.1000, pixelsPerPip: 100, pipSize: 0.0001, viewportHeight: 800);
      final wide = (mapper.priceAfterDrag(1.1000, 20) - 1.1000).abs();
      final narrow = (zoomedIn.priceAfterDrag(1.1000, 20) - 1.1000).abs();
      expect(narrow, lessThan(wide));
    });

    test('priceAfterDrag clamps to the top of the viewport on a huge upward drag', () {
      final result = mapper.priceAfterDrag(1.1000, -1000000);
      expect(result, closeTo(mapper.priceForY(0), 1e-9));
    });

    test('priceAfterDrag clamps to the bottom of the viewport on a huge downward drag', () {
      final result = mapper.priceAfterDrag(1.1000, 1000000);
      expect(result, closeTo(mapper.priceForY(mapper.viewportHeight), 1e-9));
    });
  });
}
