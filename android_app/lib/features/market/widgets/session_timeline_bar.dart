import 'package:flutter/material.dart';

import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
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

  bool get isEmpty => width <= 0;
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

/// A 24-hour track with the session's window filled in, an optional
/// [overlap] band drawn over it, and a marker at the current moment.
///
/// Built from a `Stack` of positioned boxes rather than a `CustomPainter`,
/// matching `widgets/charts/regime_timeline_bar.dart` -- there is no curve
/// or path here, only rectangles, and a painter would have to be handed
/// every token colour as a constructor argument.
class SessionTimelineBar extends StatelessWidget {
  const SessionTimelineBar({
    super.key,
    required this.geometry,
    required this.nowFraction,
    required this.accent,
    this.overlap,
    this.semanticsLabel,
    this.height = 10,
  });

  final SessionBarGeometry geometry;
  final double nowFraction;
  final Color accent;

  /// The London/New York overlap, when this row is one of those two. Drawn
  /// at full accent strength over the window fill so the highest-volume
  /// part of the day is visible on the row itself, not only in the card
  /// below the table.
  final SessionBarGeometry? overlap;

  /// Screen-reader text. The bar is otherwise pure colour, which reads as
  /// nothing at all.
  final String? semanticsLabel;

  final double height;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    const markerWidth = AppStroke.emphasis * 2;
    final band = overlap;

    final bar = SizedBox(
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
                if (!geometry.isEmpty)
                  Positioned(
                    left: geometry.start * trackWidth,
                    width: geometry.width * trackWidth,
                    top: 0,
                    bottom: 0,
                    child: ColoredBox(color: accent.withValues(alpha: 0.45)),
                  ),
                if (band != null && !band.isEmpty)
                  Positioned(
                    left: band.start * trackWidth,
                    width: band.width * trackWidth,
                    top: 0,
                    bottom: 0,
                    child: ColoredBox(color: accent),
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

    return semanticsLabel == null
        ? bar
        : Semantics(label: semanticsLabel, child: bar);
  }
}

/// The shared 00/06/12/18/24 hour axis under a column of
/// [SessionTimelineBar]s.
///
/// Labels sit at their true fraction of the day rather than being spread by
/// `MainAxisAlignment.spaceBetween`, which only lands correctly for evenly
/// spaced labels and silently lies the moment the set changes. End labels
/// are pulled inside the track so "00" and "24" are not half clipped.
class SessionHourAxis extends StatelessWidget {
  const SessionHourAxis({super.key, this.hours = const [0, 6, 12, 18, 24]});

  final List<int> hours;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final style = context.text.labelSmall?.copyWith(
      color: tokens.textSecondary,
      fontFeatures: AppTypography.numericFeatures,
    );

    return SizedBox(
      height: 14,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          const labelWidth = 20.0;
          return Stack(
            children: [
              for (final hour in hours)
                Positioned(
                  left: ((hour / 24) * width - labelWidth / 2)
                      .clamp(0.0, (width - labelWidth).clamp(0.0, double.infinity)),
                  width: labelWidth,
                  top: 0,
                  child: Text(
                    hour.toString().padLeft(2, '0'),
                    textAlign: TextAlign.center,
                    style: style,
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
