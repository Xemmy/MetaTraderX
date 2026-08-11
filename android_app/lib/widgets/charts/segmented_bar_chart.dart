import 'package:flutter/material.dart';

import '../../core/theme/app_spacing.dart';
import '../../core/theme/theme_context.dart';
import 'chart_geometry.dart';

/// A horizontal bar split into proportional segments, with a legend.
///
/// For "how is this total divided" questions -- exposure across symbols,
/// managed versus hand-opened P&L. A pie would answer the same question worse:
/// these are read side by side with other rows, and a bar shares their
/// baseline.
class SegmentedBarChart extends StatelessWidget {
  const SegmentedBarChart({
    super.key,
    required this.segments,
    this.trailingOf,
    this.height = 10,
    this.maxSegments = 4,
  });

  final List<BarSegment> segments;

  /// Optional per-segment value shown after its label -- lots, money, whatever
  /// the bar is actually of. Not derived from `value`, because the bar is
  /// usually proportioned by one figure (risk) while the legend states
  /// another (lots).
  ///
  /// Receives the segment *after* bucketing, so
  /// [BucketedSegment.sources] names every input segment folded into it.
  /// Sum over that rather than matching on `label`: the synthesised "Other"
  /// bucket matches no input label, and a label lookup leaves it blank.
  final String Function(BucketedSegment segment)? trailingOf;

  final double height;
  final int maxSegments;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final shown = bucketSegments(segments, limit: maxSegments);
    if (shown.isEmpty) return const SizedBox.shrink();

    // Brand, positive, secondary, then a muted repeat. Deliberately NOT the
    // full accent set: negative means loss everywhere else in this app, and
    // borrowing it for "the third symbol" would teach the opposite.
    final palette = <Color>[
      tokens.brand,
      tokens.positive,
      tokens.textSecondary,
      tokens.brand.withValues(alpha: 0.55),
      tokens.positive.withValues(alpha: 0.55),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final widths = segmentWidths(
              [for (final s in shown) (label: s.label, value: s.value)],
              constraints.maxWidth,
            );
            return SizedBox(
              height: height,
              child: Row(
                children: [
                  for (var i = 0; i < shown.length; i++) ...[
                    if (i > 0) const SizedBox(width: AppSpacing.xs),
                    Container(
                      width: widths[i],
                      decoration: BoxDecoration(
                        color: palette[i % palette.length],
                        borderRadius: AppRadius.pillShape,
                      ),
                    ),
                  ],
                ],
              ),
            );
          },
        ),
        AppSpacing.gapMd,
        Wrap(
          spacing: AppSpacing.lg,
          runSpacing: AppSpacing.sm,
          children: [
            for (var i = 0; i < shown.length; i++)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: palette[i % palette.length],
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Text(shown[i].label, style: context.text.labelMedium),
                  if (trailingOf != null) ...[
                    const SizedBox(width: AppSpacing.xs),
                    Text(trailingOf!(shown[i]), style: context.text.labelMedium?.copyWith(color: tokens.textPrimary)),
                  ],
                ],
              ),
          ],
        ),
      ],
    );
  }
}
