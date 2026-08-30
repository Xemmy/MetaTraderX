import 'package:android_app/features/market/widgets/session_timeline_bar.dart';
import 'package:flutter_test/flutter_test.dart';

/// Pure geometry for the 24h session track. Kept separate from the screen
/// test because none of it needs a widget pumped -- same split as
/// `chart_geometry_test.dart`.
void main() {
  final dayStart = DateTime(2026, 6, 15);

  group('dayFraction', () {
    test('maps a local time onto 0..1 across the day', () {
      expect(dayFraction(dayStart, dayStart), 0.0);
      expect(dayFraction(dayStart.add(const Duration(hours: 6)), dayStart), closeTo(0.25, 1e-9));
      expect(dayFraction(dayStart.add(const Duration(hours: 12)), dayStart), closeTo(0.5, 1e-9));
      expect(dayFraction(dayStart.add(const Duration(hours: 18)), dayStart), closeTo(0.75, 1e-9));
    });

    test('clamps rather than running off either end of the axis', () {
      // A window that runs past local midnight, and one that started
      // yesterday, both have to render inside today's track.
      expect(dayFraction(dayStart.add(const Duration(hours: 30)), dayStart), 1.0);
      expect(dayFraction(dayStart.subtract(const Duration(hours: 3)), dayStart), 0.0);
    });
  });

  group('barGeometry', () {
    test('a same-day window occupies its own slice', () {
      // London in northern summer, UAE time: 11:00-20:00.
      final geometry = barGeometry(
        openLocal: dayStart.add(const Duration(hours: 11)),
        closeLocal: dayStart.add(const Duration(hours: 20)),
        dayStart: dayStart,
      );
      expect(geometry.start, closeTo(11 / 24, 1e-9));
      expect(geometry.end, closeTo(20 / 24, 1e-9));
      expect(geometry.width, closeTo(9 / 24, 1e-9));
    });

    test('a window crossing midnight stops at the right edge', () {
      // New York in northern summer, UAE time: 16:00-01:00 the next day.
      // The track can only honestly show the part that falls on this day.
      final geometry = barGeometry(
        openLocal: dayStart.add(const Duration(hours: 16)),
        closeLocal: dayStart.add(const Duration(hours: 25)),
        dayStart: dayStart,
      );
      expect(geometry.start, closeTo(16 / 24, 1e-9));
      expect(geometry.end, 1.0);
      expect(geometry.width, closeTo(8 / 24, 1e-9));
    });

    test('width is never negative', () {
      final geometry = barGeometry(
        openLocal: dayStart.add(const Duration(hours: 20)),
        closeLocal: dayStart.add(const Duration(hours: 2)),
        dayStart: dayStart,
      );
      expect(geometry.width, greaterThanOrEqualTo(0.0));
    });
  });
}
