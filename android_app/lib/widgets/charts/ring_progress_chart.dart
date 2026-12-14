import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/theme/theme_context.dart';
import 'chart_geometry.dart';
import 'instrument_dial.dart';

/// One ring's worth of data.
class RingSpec {
  const RingSpec({
    required this.value,
    required this.max,
    required this.color,
    required this.label,
  });

  final double value;
  final double max;
  final Color color;

  /// For the accessibility label -- the ring itself carries no text.
  final String label;
}

/// Concentric ring progress, outermost first.
///
/// Each ring is an arc on a full-circle groove, starting at 12 o'clock and
/// winding clockwise. Used for drawdown-against-ceiling and margin level,
/// where the *proportion of a limit consumed* is the reading that matters and
/// a bar would waste the width.
class RingProgressChart extends StatelessWidget {
  const RingProgressChart({
    super.key,
    required this.rings,
    this.size = 172,
    this.stroke = 12,
    this.center,
    this.semanticsLabel,
  });

  final List<RingSpec> rings;
  final double size;
  final double stroke;

  /// Drawn in the hole. The figure the rings are about belongs here, where the
  /// eye already is.
  final Widget? center;

  /// Replaces the generated "label: value of max" announcement. Callers
  /// whose reading can be unknown must pass one: the generated label reads
  /// the placeholder value as a real figure ("0.0 of 100.0").
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final label = semanticsLabel ??
        rings.map((r) => '${r.label}: ${r.value.toStringAsFixed(1)} of ${r.max.toStringAsFixed(1)}').join('. ');

    // Chronograph: a single ring reads as a watch sub-dial. Same value, same
    // colour, same centre figure -- only the drawing changes.
    if (rings.length == 1 && context.ornament.instrumentDials) {
      final ring = rings.single;
      return Semantics(
        label: label,
        excludeSemantics: semanticsLabel != null,
        child: InstrumentDial(
          fraction: ringSweepFraction(ring.value, ring.max),
          color: ring.color,
          size: size,
          center: center,
          sweepKey: ring.label,
        ),
      );
    }

    return Semantics(
      label: label,
      excludeSemantics: semanticsLabel != null,
      child: SizedBox(
        width: size,
        height: size,
        child: Stack(
          alignment: Alignment.center,
          children: [
            CustomPaint(
              size: Size.square(size),
              painter: _RingPainter(rings: rings, stroke: stroke, track: tokens.border),
            ),
            if (center != null) center!,
          ],
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  const _RingPainter({required this.rings, required this.stroke, required this.track});

  final List<RingSpec> rings;
  final double stroke;
  final Color track;

  @override
  void paint(Canvas canvas, Size size) {
    final centre = Offset(size.width / 2, size.height / 2);

    for (var i = 0; i < rings.length; i++) {
      final radius = ringRadius(size: size.width, index: i, stroke: stroke);
      // Ran out of radius -- draw the rings that fit rather than arcs with
      // negative radii.
      if (radius == null) break;

      final ring = rings[i];
      final rect = Rect.fromCircle(center: centre, radius: radius);

      canvas.drawCircle(
        centre,
        radius,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..color = track,
      );

      final fraction = ringSweepFraction(ring.value, ring.max);
      if (fraction <= 0) continue;

      canvas.drawArc(
        rect,
        ringStartAngle,
        fraction * 2 * math.pi,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..strokeCap = StrokeCap.round
          ..color = ring.color,
      );
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.stroke != stroke ||
      old.track != track ||
      old.rings.length != rings.length ||
      _changed(old.rings, rings);

  static bool _changed(List<RingSpec> a, List<RingSpec> b) {
    for (var i = 0; i < a.length; i++) {
      if (a[i].value != b[i].value || a[i].max != b[i].max || a[i].color != b[i].color) return true;
    }
    return false;
  }
}
