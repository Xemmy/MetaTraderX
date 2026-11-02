import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/theme/app_spacing.dart';
import '../../core/theme/theme_context.dart';
import '../entrance.dart';

/// A watch sub-dial: a 270-degree minute track with gilt indices at every
/// quarter, a value arc and a short pointer. Chronograph's take on a
/// single-ring gauge (see `RingProgressChart`), drawn when the design's
/// ornament asks for it.
///
/// [fraction] is 0..1 of the scale. The pointer settles on a new reading
/// (easeOutBack, [AppMotion.settle]); it sweeps up from zero only the first
/// time [sweepKey] is shown in a launch, and never with reduce-motion on.
///
/// Battery: the face (rays, ticks, track) never changes, so it is painted
/// once into its own layer; only the thin arc and pointer repaint, and only
/// while they are moving.
class InstrumentDial extends StatefulWidget {
  const InstrumentDial({
    super.key,
    required this.fraction,
    required this.color,
    required this.size,
    this.center,
    this.sweepKey,
  });

  final double fraction;
  final Color color;
  final double size;
  final Widget? center;

  /// Identifies this dial for the once-per-launch sweep. Null: no sweep.
  final String? sweepKey;

  @override
  State<InstrumentDial> createState() => _InstrumentDialState();
}

class _InstrumentDialState extends State<InstrumentDial> {
  double? _begin;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final key = widget.sweepKey;
    _begin ??= key != null && !context.reduceMotion && EntranceRegistry.claim('dial:$key') ? 0.0 : _clamped;
  }

  double get _clamped => widget.fraction.isFinite ? widget.fraction.clamp(0.0, 1.0) : 0.0;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final ornament = context.ornament;
    final size = Size.square(widget.size);

    return SizedBox.fromSize(
      size: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          RepaintBoundary(
            child: CustomPaint(
              size: size,
              isComplex: true,
              painter: _DialFacePainter(
                face: tokens.surfaceRaised,
                rim: tokens.border,
                ray: tokens.textPrimary.withValues(alpha: tokens.isDark ? 0.045 : 0.05),
                tick: ornament.tick ?? tokens.textSecondary,
                index: tokens.brand,
                track: tokens.border,
              ),
            ),
          ),
          RepaintBoundary(
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: _begin, end: _clamped),
              duration: context.reduceMotion ? Duration.zero : AppMotion.settle,
              curve: Curves.easeOutBack,
              builder: (context, value, _) => CustomPaint(
                size: size,
                painter: _DialValuePainter(value: value, color: widget.color, pointer: tokens.textPrimary),
              ),
            ),
          ),
          if (widget.center != null) widget.center!,
        ],
      ),
    );
  }
}

/// 0 sits at 7:30, the full scale at 4:30 -- 270 degrees, clockwise.
const double _start = math.pi * 0.75;
const double _sweep = math.pi * 1.5;

double _angleAt(double fraction) => _start + _sweep * fraction;

Offset _polar(Offset c, double r, double a) => c + Offset(math.cos(a) * r, math.sin(a) * r);

class _DialFacePainter extends CustomPainter {
  const _DialFacePainter({
    required this.face,
    required this.rim,
    required this.ray,
    required this.tick,
    required this.index,
    required this.track,
  });

  final Color face;
  final Color rim;
  final Color ray;
  final Color tick;
  final Color index;
  final Color track;

  @override
  void paint(Canvas canvas, Size size) {
    final r = size.shortestSide / 2;
    final c = size.center(Offset.zero);
    final scale = (size.shortestSide / 132).clamp(0.6, 2.0);

    canvas.drawCircle(c, r - 1, Paint()..color = face);
    canvas.drawCircle(
      c,
      r - 1,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = rim,
    );

    // Sunray finish: fine rays from the centre, the way a dial is brushed.
    final rays = Paint()
      ..color = ray
      ..strokeWidth = 1;
    for (var i = 0; i < 90; i++) {
      final a = i * math.pi * 2 / 90;
      canvas.drawLine(_polar(c, r * 0.12, a), _polar(c, r * 0.97, a), rays);
    }

    // Minute track: 41 ticks over the 270-degree scale, every tenth a gilt
    // index (0, 25, 50, 75, 100%).
    final minor = Paint()
      ..color = tick
      ..strokeWidth = 1 * scale
      ..strokeCap = StrokeCap.round;
    final major = Paint()
      ..color = index
      ..strokeWidth = 1.6 * scale
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i <= 40; i++) {
      final a = _angleAt(i / 40);
      final isMajor = i % 10 == 0;
      canvas.drawLine(_polar(c, r * (isMajor ? 0.78 : 0.86), a), _polar(c, r * 0.93, a), isMajor ? major : minor);
    }

    canvas.drawArc(
      Rect.fromCircle(center: c, radius: r * 0.70),
      _start,
      _sweep,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(2.5, size.shortestSide * 0.026)
        ..strokeCap = StrokeCap.round
        ..color = track,
    );
  }

  @override
  bool shouldRepaint(_DialFacePainter old) =>
      old.face != face || old.rim != rim || old.ray != ray || old.tick != tick || old.index != index || old.track != track;
}

class _DialValuePainter extends CustomPainter {
  const _DialValuePainter({required this.value, required this.color, required this.pointer});

  /// May overshoot 0..1 briefly while settling; clamped when drawn.
  final double value;
  final Color color;
  final Color pointer;

  @override
  void paint(Canvas canvas, Size size) {
    final r = size.shortestSide / 2;
    final c = size.center(Offset.zero);
    final v = value.clamp(0.0, 1.0);
    final stroke = math.max(2.5, size.shortestSide * 0.026);

    if (v > 0) {
      canvas.drawArc(
        Rect.fromCircle(center: c, radius: r * 0.70),
        _start,
        _sweep * v,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..strokeCap = StrokeCap.round
          ..color = color,
      );
    }

    // A short pointer between the centre figure and the arc, so it never
    // crosses the reading it points at.
    final a = _angleAt(v);
    canvas.drawLine(
      _polar(c, r * 0.50, a),
      _polar(c, r * 0.64, a),
      Paint()
        ..color = pointer
        ..strokeWidth = math.max(1.5, size.shortestSide * 0.014)
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_DialValuePainter old) => old.value != value || old.color != color || old.pointer != pointer;
}
