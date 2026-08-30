import 'package:flutter/material.dart';

import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/theme_context.dart';

/// Where a session's window and the current moment sit on a 0-24h day, as
/// fractions of the day's width.
///
/// Pure geometry, no `BuildContext` -- same convention as
/// `widgets/charts/chart_geometry.dart`, so it can be unit-tested directly
/// instead of through a pumped widget.
class SessionBarGeometry {
  const SessionBarGeometry({required this.start, required this.end});

  /// Both clamped to 0..1. [end] can equal 1.0 for a window that runs past
  /// local midnight -- the bar shows the part that falls on this day, which
  /// is what a 24h axis can honestly represent.
  final double start;
  final double end;

  double get width => (end - start).clamp(0.0, 1.0);
}

/// Fraction of the device-local day at [instant], where the day starts at
/// [dayStart]. Values outside the day clamp to the edges.
double dayFraction(DateTime instant, DateTime dayStart) {
  final elapsed = instant.difference(dayStart).inMinutes / (24 * 60);
  return elapsed.clamp(0.0, 1.0);
}

SessionBarGeometry barGeometry({
  required DateTime openLocal,
  required DateTime closeLocal,
  required DateTime dayStart,
}) {
  return SessionBarGeometry(
    start: dayFraction(openLocal, dayStart),
    end: dayFraction(closeLocal, dayStart),
  );
}

/// A 24-hour track with the session's window filled in and a marker at the
/// current moment.
///
/// Built from a `Stack` of `FractionallySizedBox`es rather than a
/// `CustomPainter`, matching `widgets/charts/regime_timeline_bar.dart` --
/// there is no curve or path here, only rectangles, and a painter would
/// have to be handed every token colour as a constructor argument.
class SessionTimelineBar extends StatelessWidget {
  const SessionTimelineBar({
    super.key,
    required this.geometry,
    required this.nowFraction,
    required this.accent,
    this.height = 10,
  });

  final SessionBarGeometry geometry;
  final double nowFraction;
  final Color accent;
  final double height;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    const markerWidth = AppStroke.emphasis * 2;
    return SizedBox(
      height: height,
      child: ClipRRect(
        borderRadius: AppRadius.pillShape,
        // Explicit pixel offsets from LayoutBuilder rather than Alignment:
        // `Alignment(x, 0)` positions a child's centre within the *slack*
        // left over after its own width, so it is not a linear map from
        // fraction to left edge and would drift with the child's size.
        child: LayoutBuilder(
          builder: (context, constraints) {
            final trackWidth = constraints.maxWidth;
            final markerLeft = (nowFraction * trackWidth - markerWidth / 2)
                .clamp(0.0, (trackWidth - markerWidth).clamp(0.0, double.infinity));
            return Stack(
              children: [
                Positioned.fill(child: ColoredBox(color: tokens.surfaceRaised)),
                if (geometry.width > 0)
                  Positioned(
                    left: geometry.start * trackWidth,
                    width: geometry.width * trackWidth,
                    top: 0,
                    bottom: 0,
                    child: ColoredBox(color: accent.withValues(alpha: 0.55)),
                  ),
                // "Now" marker, drawn last so it stays readable on top of a
                // filled window.
                Positioned(
                  left: markerLeft,
                  width: markerWidth,
                  top: 0,
                  bottom: 0,
                  child: ColoredBox(color: tokens.textPrimary),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
