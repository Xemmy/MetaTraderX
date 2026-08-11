import 'dart:ui';

import 'package:android_app/widgets/charts/chart_geometry.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ringSweepFraction', () {
    test('is the plain proportion inside the limit', () {
      expect(ringSweepFraction(5, 20), 0.25);
      expect(ringSweepFraction(20, 20), 1.0);
      expect(ringSweepFraction(0, 20), 0.0);
    });

    test('clamps past the ceiling instead of winding round again', () {
      // Drawdown really can exceed the ceiling -- the EA hedges rather than
      // closing out when it trips -- and a ring past its own start would read
      // as *less* used, not more.
      expect(ringSweepFraction(26, 20), 1.0);
    });

    test('survives a zero or non-finite limit rather than dividing by it', () {
      expect(ringSweepFraction(5, 0), 0.0);
      expect(ringSweepFraction(5, -1), 0.0);
      expect(ringSweepFraction(double.nan, 20), 0.0);
      expect(ringSweepFraction(5, double.infinity), 0.0);
    });

    test('treats a negative reading as nothing used', () {
      expect(ringSweepFraction(-3, 20), 0.0);
    });
  });

  group('ringRadius', () {
    test('steps inward for each successive ring', () {
      final outer = ringRadius(size: 172, index: 0, stroke: 12)!;
      final inner = ringRadius(size: 172, index: 1, stroke: 12)!;
      expect(outer, greaterThan(inner));
      expect(outer - inner, 18); // stroke + default gap
    });

    test('returns null once the rings have eaten the radius', () {
      // The painter draws what fits rather than arcs with negative radii.
      expect(ringRadius(size: 40, index: 5, stroke: 12), isNull);
    });
  });

  group('normalizeSeries', () {
    const size = Size(100, 50);

    test('spreads points evenly across the width', () {
      final points = normalizeSeries([1, 2, 3], size);
      expect(points.map((p) => p.dx), [0, 50, 100]);
    });

    test('inverts y so a larger value sits higher', () {
      final points = normalizeSeries([1, 5], size);
      expect(points.first.dy, greaterThan(points.last.dy));
    });

    test('centres a flat series instead of dividing by a zero span', () {
      final points = normalizeSeries([7, 7, 7], size);
      for (final p in points) {
        expect(p.dy, closeTo(size.height / 2, 0.01));
      }
    });

    test('centres a single sample, and returns nothing for none', () {
      expect(normalizeSeries([7], size).single.dy, closeTo(size.height / 2, 0.01));
      expect(normalizeSeries([], size), isEmpty);
    });

    test('keeps every point inside the box', () {
      final points = normalizeSeries([10, 90, 40, 70], size);
      for (final p in points) {
        expect(p.dy, inInclusiveRange(0, size.height));
        expect(p.dx, inInclusiveRange(0, size.width));
      }
    });
  });

  group('smoothPath', () {
    test('passes exactly through the first and last sample', () {
      // Catmull-Rom is used precisely so the curve hits its samples -- a
      // curve that only approximates them can show a dip the account never
      // took.
      final points = normalizeSeries([1, 9, 3, 6], const Size(100, 50));
      final metric = smoothPath(points).computeMetrics().single;

      final start = metric.getTangentForOffset(0)!.position;
      final end = metric.getTangentForOffset(metric.length)!.position;

      expect(start.dx, closeTo(points.first.dx, 0.01));
      expect(start.dy, closeTo(points.first.dy, 0.01));
      expect(end.dx, closeTo(points.last.dx, 0.01));
      expect(end.dy, closeTo(points.last.dy, 0.01));
    });

    test('is empty for no points and degenerate for one', () {
      expect(smoothPath(const []).computeMetrics().isEmpty, isTrue);
      expect(smoothPath(const [Offset(1, 2)]).computeMetrics().isEmpty, isTrue);
    });
  });

  group('segmentWidths', () {
    test('divides proportionally, less the gaps', () {
      final widths = segmentWidths(
        [(label: 'a', value: 3), (label: 'b', value: 1)],
        104,
        gap: 4,
        minWidth: 0,
      );
      // 104 - 4 gap = 100 usable, split 3:1.
      expect(widths[0], closeTo(75, 0.01));
      expect(widths[1], closeTo(25, 0.01));
    });

    test('always fills exactly the width it was given', () {
      // Reserving the minimums up front rather than rescaling afterwards is
      // what makes this exact rather than approximate.
      final widths = segmentWidths(
        [(label: 'a', value: 1000), (label: 'b', value: 1), (label: 'c', value: 40)],
        200,
        gap: 4,
      );
      final used = widths.fold<double>(0, (s, w) => s + w) + 4 * 2;
      expect(used, closeTo(200, 0.001));
    });

    test('splits evenly when the minimums cannot all fit', () {
      final segments = [for (var i = 0; i < 10; i++) (label: '\$i', value: (i + 1).toDouble())];
      final widths = segmentWidths(segments, 30, gap: 0, minWidth: 6);
      expect(widths, everyElement(closeTo(3, 0.001)));
    });

    test('keeps a tiny non-zero segment visible', () {
      final widths = segmentWidths(
        [(label: 'big', value: 1000), (label: 'tiny', value: 1)],
        200,
        minWidth: 6,
      );
      expect(widths[1], greaterThanOrEqualTo(6.0));
    });

    test('never exceeds the width it was given, even with minimums applied', () {
      final segments = [for (var i = 0; i < 12; i++) (label: '$i', value: 1.0)];
      final widths = segmentWidths(segments, 40, gap: 2, minWidth: 6);
      final used = widths.fold<double>(0, (s, w) => s + w) + 2 * (segments.length - 1);
      expect(used, lessThanOrEqualTo(40.01));
    });

    test('gives a zero-valued segment no width at all', () {
      // Absent, not merely small.
      final widths = segmentWidths(
        [(label: 'a', value: 5), (label: 'b', value: 0)],
        100,
      );
      expect(widths[1], 0);
    });

    test('returns zeroes rather than NaN when everything is zero', () {
      final widths = segmentWidths([(label: 'a', value: 0), (label: 'b', value: 0)], 100);
      expect(widths, everyElement(0.0));
    });

    test('handles an empty list and a zero width', () {
      expect(segmentWidths([], 100), isEmpty);
      expect(segmentWidths([(label: 'a', value: 1)], 0), isEmpty);
    });
  });

  group('bucketSegments', () {
    List<BarSegment> of(List<double> values) =>
        [for (var i = 0; i < values.length; i++) (label: '$i', value: values[i])];

    test('leaves a list that already fits in its own order and values', () {
      final result = bucketSegments(of([3, 2, 1]), limit: 4);
      expect(result.map((s) => s.label), ['0', '1', '2']);
      expect(result.map((s) => s.value), [3, 2, 1]);
    });

    test('does not create an Other bucket for a single leftover', () {
      // Naming it costs nothing and reads better than hiding it.
      final result = bucketSegments(of([5, 4, 3, 2, 1]), limit: 4);
      expect(result.length, 5);
      expect(result.map((s) => s.label), isNot(contains('Other')));
    });

    test('folds a long tail into Other, largest kept', () {
      final result = bucketSegments(of([10, 9, 8, 7, 3, 2, 1]), limit: 4);
      expect(result.length, 5);
      expect(result.last.label, 'Other');
      expect(result.last.value, 6); // 3 + 2 + 1
      expect(result.take(4).map((s) => s.value), [10, 9, 8, 7]);
    });

    test('every segment names the inputs it was built from', () {
      // What lets a legend state a figure for Other, which matches no input
      // label and so rendered blank when callers looked trailing values up
      // by label alone.
      final result = bucketSegments(of([10, 9, 8, 7, 3, 2, 1]), limit: 4);
      expect(result.take(4).map((s) => s.sources), [
        ['0'],
        ['1'],
        ['2'],
        ['3'],
      ]);
      expect(result.last.sources, ['4', '5', '6']);
    });

    test('an unfolded list still carries per-segment sources', () {
      expect(
        bucketSegments(of([3, 2, 1]), limit: 4).map((s) => s.sources),
        [
          ['0'],
          ['1'],
          ['2'],
        ],
      );
    });
  });
}
