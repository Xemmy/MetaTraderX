import 'package:flutter/material.dart';

import '../../core/theme/app_spacing.dart';
import '../../core/theme/theme_context.dart';
import '../entrance.dart';
import 'chart_geometry.dart';

/// A smooth line with a vertical gradient fading out beneath it.
///
/// Deliberately axis-free and non-interactive: this shows *shape* -- did
/// equity drift down over the session, is the curve steepening -- and the
/// exact figures are always stated as text beside it. Real charting with
/// crosshairs and zoom already lives in the TradingView view.
///
/// With the design's entrance ornament (Chronograph) and a [drawInKey], the
/// line draws in left to right the first time it is shown in a launch.
class GradientLineChart extends StatefulWidget {
  const GradientLineChart({
    super.key,
    required this.values,
    required this.color,
    this.height = 72,
    this.strokeWidth = 2,
    this.drawInKey,
  });

  final List<double> values;
  final Color color;
  final double height;
  final double strokeWidth;

  /// Identifies this chart for the once-per-launch draw-in. Null: none.
  final String? drawInKey;

  @override
  State<GradientLineChart> createState() => _GradientLineChartState();
}

class _GradientLineChartState extends State<GradientLineChart> {
  bool? _drawIn;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final key = widget.drawInKey;
    _drawIn ??= key != null &&
        context.ornament.entrance &&
        !context.reduceMotion &&
        widget.values.length >= 2 &&
        EntranceRegistry.claim('chart:$key');
  }

  @override
  Widget build(BuildContext context) {
    // One point cannot describe a shape, and an empty box is a clearer
    // "nothing to show yet" than a flat line implying a flat account.
    if (widget.values.length < 2) return SizedBox(height: widget.height);

    Widget paint(double reveal) => CustomPaint(
          painter: _LinePainter(
            values: widget.values,
            color: widget.color,
            strokeWidth: widget.strokeWidth,
            reveal: reveal,
          ),
        );

    return SizedBox(
      height: widget.height,
      width: double.infinity,
      child: RepaintBoundary(
        child: _drawIn == true
            ? TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: 1),
                duration: AppMotion.drawIn,
                curve: Curves.easeOutCubic,
                builder: (context, v, _) => paint(v),
              )
            : paint(1),
      ),
    );
  }
}

class _LinePainter extends CustomPainter {
  const _LinePainter({required this.values, required this.color, required this.strokeWidth, this.reveal = 1});

  final List<double> values;
  final Color color;
  final double strokeWidth;

  /// 0..1 of the width drawn so far (the draw-in); 1 is the whole line.
  final double reveal;

  @override
  void paint(Canvas canvas, Size size) {
    final points = normalizeSeries(values, size);
    if (points.length < 2) return;
    if (reveal < 1) canvas.clipRect(Rect.fromLTWH(-strokeWidth * 2, -strokeWidth * 2, size.width * reveal + strokeWidth * 2, size.height + strokeWidth * 4));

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
      old.reveal != reveal ||
      old.color != color ||
      old.strokeWidth != strokeWidth ||
      old.values.length != values.length ||
      old.values.last != values.last;
}
