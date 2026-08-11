import 'dart:math' as math;
import 'dart:ui';

/// Pure geometry for the three chart primitives.
///
/// Kept widget-free and in its own file so it can be unit-tested directly,
/// the same way `grid_calculator.dart`, `price_axis_mapper.dart`,
/// `position_average_calculator.dart` and `tranche_splitter.dart` already
/// separate their arithmetic from the widgets that draw it. Nothing here
/// touches a Canvas or a BuildContext.

// ------------------------------------------------------------------ rings ---

/// Fraction of a full turn a ring should sweep for [value] out of [max].
///
/// Clamped to 0..1: a drawdown reading above the ceiling is a real thing that
/// happens (the EA hedges rather than closing out when it trips), and a ring
/// winding past its own start would read as *less* used, not more.
double ringSweepFraction(double value, double max) {
  if (max <= 0 || !value.isFinite || !max.isFinite) return 0;
  return (value / max).clamp(0.0, 1.0);
}

/// Radius of ring [index], counting outward-in, for a square of [size].
///
/// Returns null once the rings have eaten the available radius, so a caller
/// asked for more rings than fit simply draws fewer instead of painting
/// negative-radius arcs.
double? ringRadius({
  required double size,
  required int index,
  required double stroke,
  double gap = 6,
}) {
  final radius = size / 2 - stroke / 2 - index * (stroke + gap);
  return radius <= 0 ? null : radius;
}

/// Arcs start at 12 o'clock and wind clockwise, which is how every gauge a
/// trader has ever read works.
const double ringStartAngle = -math.pi / 2;

// ------------------------------------------------------------------ lines ---

/// Maps a value series into canvas points, y-inverted so larger values sit
/// higher.
///
/// A flat series (every value identical, including a single sample) is
/// centred vertically rather than divided by a zero span.
List<Offset> normalizeSeries(List<double> values, Size size, {double padding = 4}) {
  if (values.isEmpty) return const [];

  final usableHeight = math.max(0.0, size.height - padding * 2);
  if (values.length == 1) {
    return [Offset(size.width / 2, padding + usableHeight / 2)];
  }

  var min = values.first;
  var max = values.first;
  for (final v in values) {
    if (v < min) min = v;
    if (v > max) max = v;
  }
  final span = max - min;

  return [
    for (var i = 0; i < values.length; i++)
      Offset(
        (i / (values.length - 1)) * size.width,
        span == 0
            ? padding + usableHeight / 2
            : padding + usableHeight - ((values[i] - min) / span) * usableHeight,
      ),
  ];
}

/// A smooth path through [points], as cubic segments with Catmull-Rom control
/// points.
///
/// Catmull-Rom rather than a plain quadratic-through-midpoints because it
/// passes exactly through every sample. On an equity curve that matters: a
/// curve that merely approximates its samples can show a dip the account
/// never took.
Path smoothPath(List<Offset> points) {
  final path = Path();
  if (points.isEmpty) return path;

  path.moveTo(points.first.dx, points.first.dy);
  if (points.length == 1) return path;

  for (var i = 0; i < points.length - 1; i++) {
    final p0 = i == 0 ? points[i] : points[i - 1];
    final p1 = points[i];
    final p2 = points[i + 1];
    final p3 = i + 2 < points.length ? points[i + 2] : p2;

    path.cubicTo(
      p1.dx + (p2.dx - p0.dx) / 6,
      p1.dy + (p2.dy - p0.dy) / 6,
      p2.dx - (p3.dx - p1.dx) / 6,
      p2.dy - (p3.dy - p1.dy) / 6,
      p2.dx,
      p2.dy,
    );
  }
  return path;
}

// --------------------------------------------------------------- segments ---

/// One segment's share of a segmented bar.
typedef BarSegment = ({String label, double value});

/// A segment after [bucketSegments] has run, carrying the labels of every
/// input segment folded into it.
///
/// [sources] exists so a legend can state a value for the synthesised "Other"
/// bucket. Without it a caller can only look its trailing figure up by label,
/// and "Other" matches no input segment -- which left the one entry
/// aggregating the most symbols as the only one with no number beside it.
/// A plain (unfolded) segment carries its own single label here.
typedef BucketedSegment = ({String label, double value, List<String> sources});

/// Widths, in logical pixels, for [segments] laid across [totalWidth].
///
/// Two rules beyond simple proportion:
///
/// - a non-zero segment never renders thinner than [minWidth], so a symbol
///   carrying real risk cannot vanish next to a much larger one;
/// - the result is rescaled to fit exactly, so those minimums cannot push the
///   bar past its container.
///
/// Zero-valued segments get zero width -- they are genuinely absent, not
/// merely small.
List<double> segmentWidths(
  List<BarSegment> segments,
  double totalWidth, {
  double gap = 4,
  double minWidth = 6,
}) {
  if (segments.isEmpty || totalWidth <= 0) return const [];

  final available = math.max(0.0, totalWidth - gap * (segments.length - 1));
  if (available <= 0) return List.filled(segments.length, 0);

  var total = 0.0;
  var visible = 0;
  for (final s in segments) {
    if (s.value > 0) {
      total += s.value;
      visible++;
    }
  }
  if (total <= 0) return List.filled(segments.length, 0);

  // Reserve the minimums first, then share what is left out proportionally.
  //
  // The obvious approach -- take the proportional width, raise anything below
  // the minimum, then rescale the lot to fit -- does not work: the rescale
  // shrinks the raised segments straight back under the minimum it just
  // applied. Reserving up front means both guarantees hold at once, and the
  // widths still sum to exactly [available].
  final reserved = minWidth * visible;
  if (reserved >= available) {
    // Too many segments to honour the minimum at this width. Split evenly --
    // the legend still names them, and equal slivers are a more honest
    // "everything is small" than an arbitrary subset getting the space.
    final each = available / visible;
    return [for (final s in segments) s.value <= 0 ? 0.0 : each];
  }

  final remainder = available - reserved;
  return [
    for (final s in segments)
      s.value <= 0 ? 0.0 : minWidth + (s.value / total) * remainder,
  ];
}

/// Keeps the [limit] largest segments and folds the rest into one labelled
/// [otherLabel], so a long tail of small symbols does not turn the legend
/// into a wall.
///
/// Keeps the input's own order and values when it already fits, and never
/// creates an "Other" bucket for a single leftover segment -- naming it costs
/// nothing and reads better than hiding it.
///
/// Every returned segment carries the input labels it was built from in
/// [BucketedSegment.sources], so a caller can compute a legend figure for the
/// folded bucket as well as for the named ones.
List<BucketedSegment> bucketSegments(
  List<BarSegment> segments, {
  int limit = 4,
  String otherLabel = 'Other',
}) {
  BucketedSegment own(BarSegment s) => (label: s.label, value: s.value, sources: [s.label]);

  if (segments.length <= limit) return [for (final s in segments) own(s)];

  final sorted = [...segments]..sort((a, b) => b.value.compareTo(a.value));
  if (segments.length == limit + 1) return [for (final s in sorted) own(s)];

  final kept = sorted.take(limit);
  final rest = sorted.skip(limit).toList();
  return [
    for (final s in kept) own(s),
    (
      label: otherLabel,
      value: rest.fold<double>(0, (sum, s) => sum + s.value),
      sources: [for (final s in rest) s.label],
    ),
  ];
}
