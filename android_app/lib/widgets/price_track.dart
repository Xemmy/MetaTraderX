import 'package:flutter/material.dart';

import '../core/theme/theme_context.dart';
import '../core/utils/price_track.dart';

/// One position's price track: a hairline with the stop loss (loss colour)
/// and take profit (profit colour) at its ends, the entry as a gilt index
/// and the current price as a dot. The stretch between entry and now is
/// tinted by whether the trade is up or down.
///
/// Shown only when the design's `priceTrack` ornament is on and the position
/// has an entry, a current price and at least one of SL / TP; otherwise it
/// renders nothing. Static -- it repaints only when a level moves.
class PositionPriceTrack extends StatelessWidget {
  const PositionPriceTrack({
    super.key,
    required this.entry,
    required this.now,
    required this.sl,
    required this.tp,
    required this.pnl,
    required this.digits,
  });

  final double? entry;
  final double? now;
  final double? sl;
  final double? tp;

  /// The position's P&L, for the tint between entry and now.
  final double pnl;
  final int digits;

  @override
  Widget build(BuildContext context) {
    if (!context.ornament.priceTrack) return const SizedBox.shrink();
    final track = PriceTrack.from(entry: entry, now: now, sl: sl, tp: tp);
    if (track == null) return const SizedBox.shrink();

    final tokens = context.tokens;
    String p(double v) => v.toStringAsFixed(digits);
    final label = [
      if (sl != null) 'stop loss ${p(sl!)}',
      'entry ${p(entry!)}',
      'now ${p(now!)}',
      if (tp != null) 'take profit ${p(tp!)}',
    ].join(', ');

    return Semantics(
      label: 'Price track: $label',
      child: ExcludeSemantics(
        child: Padding(
          padding: const EdgeInsets.only(top: 6),
          child: RepaintBoundary(
            child: CustomPaint(
              size: const Size(double.infinity, 16),
              painter: _TrackPainter(
                track: track,
                line: tokens.border,
                stop: tokens.negative,
                target: tokens.positive,
                entry: tokens.brand,
                now: tokens.textPrimary,
                zone: tokens.pnl(pnl),
                ground: tokens.surface,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TrackPainter extends CustomPainter {
  const _TrackPainter({
    required this.track,
    required this.line,
    required this.stop,
    required this.target,
    required this.entry,
    required this.now,
    required this.zone,
    required this.ground,
  });

  final PriceTrack track;
  final Color line;
  final Color stop;
  final Color target;
  final Color entry;
  final Color now;
  final Color zone;
  final Color ground;

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height / 2;
    double x(double f) => f * size.width;

    canvas.drawLine(Offset(0, y), Offset(size.width, y), Paint()..color = line..strokeWidth = 1);

    final a = x(track.entry);
    final b = x(track.now);
    canvas.drawLine(
      Offset(a < b ? a : b, y),
      Offset(a < b ? b : a, y),
      Paint()
        ..color = zone.withValues(alpha: 0.7)
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round,
    );

    void tick(double f, Color c, double w) =>
        canvas.drawLine(Offset(x(f), 1), Offset(x(f), size.height - 1), Paint()
          ..color = c
          ..strokeWidth = w
          ..strokeCap = StrokeCap.round);

    if (track.stop != null) tick(track.stop!, stop, 2);
    if (track.target != null) tick(track.target!, target, 2);
    tick(track.entry, entry, 2);

    canvas.drawCircle(Offset(b, y), 5, Paint()..color = ground);
    canvas.drawCircle(Offset(b, y), 3.5, Paint()..color = now);
  }

  @override
  bool shouldRepaint(_TrackPainter old) =>
      old.track.entry != track.entry ||
      old.track.now != track.now ||
      old.track.stop != track.stop ||
      old.track.target != track.target ||
      old.line != line ||
      old.stop != stop ||
      old.target != target ||
      old.entry != entry ||
      old.now != now ||
      old.zone != zone ||
      old.ground != ground;
}
