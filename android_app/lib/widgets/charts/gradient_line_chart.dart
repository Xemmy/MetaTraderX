import 'package:flutter/material.dart';

import 'chart_geometry.dart';

/// A smooth line with a vertical gradient fading out beneath it.
///
/// Deliberately axis-free and non-interactive: this shows *shape* -- did
/// equity drift down over the session, is the curve steepening -- and the
/// exact figures are always stated as text beside it. Real charting with
/// crosshairs and zoom already lives in the TradingView view.
class GradientLineChart extends StatelessWidget {
  const GradientLineChart({
    super.key,
    required this.values,
    required this.color,
    this.height = 72,
    this.strokeWidth = 2,
  });

  final List<double> values;
  final Color color;
  final double height;
  final double strokeWidth;

  @override
  Widget build(BuildContext context) {
    // One point cannot describe a shape, and an empty box is a clearer
    // "nothing to show yet" than a flat line implying a flat account.
    if (values.length < 2) return SizedBox(height: height);

    return SizedBox(
      height: height,
      width: double.infinity,
      child: CustomPaint(
        painter: _LinePainter(values: values, color: color, strokeWidth: strokeWidth),
      ),
    );
  }
}

class _LinePainter extends CustomPainter {
  const _LinePainter({required this.values, required this.color, required this.strokeWidth});

  final List<double> values;
  final Color color;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final points = normalizeSeries(values, size);
    if (points.length < 2) return;

    final line = smoothPath(points);

    // The fill is the same path closed down to the baseline, so the gradient
    // sits exactly under the curve rather than under a straightened copy.
    final fill = Path.from(line)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();

    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [color.withValues(alpha: 0.28), color.withValues(alpha: 0)],
        ).createShader(Offset.zero & size),
    );

    canvas.drawPath(
      line,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = color,
    );

    // The latest reading is the one being asked about, so it gets a dot.
    canvas.drawCircle(points.last, strokeWidth * 1.6, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_LinePainter old) =>
      old.color != color ||
      old.strokeWidth != strokeWidth ||
      old.values.length != values.length ||
      old.values.last != values.last;
}
