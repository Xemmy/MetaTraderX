import 'package:flutter/material.dart';

import '../../core/models/market_regime.dart';
import '../../core/models/regime_history.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/theme_context.dart';

/// A strip of equal-width segments, oldest to newest, one per retained
/// [RegimeHistory] reading -- "Grid Safe" (ranging) in [AppTokens.positive],
/// "Grid Danger" (trending) in [AppTokens.negative], the same colouring
/// `smart_analysis_panel.dart`'s Market Regime Badge already uses.
///
/// Equal width rather than time-proportioned: `MARKET_REGIME` fires once per
/// candle close, so each segment already represents one candle -- an equal
/// slice is what "one reading" actually looks like, and there is no gap
/// duration in the payload to proportion by anyway.
class RegimeTimelineBar extends StatelessWidget {
  const RegimeTimelineBar({super.key, required this.history, this.height = 22});

  final RegimeHistory history;
  final double height;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;

    if (history.isEmpty) {
      return Text('No regime readings yet this session.', style: context.text.bodySmall);
    }

    final latest = history.samples.last;

    return Semantics(
      label: 'Regime timeline for ${history.symbol ?? "--"}, ${history.samples.length} readings. '
          'Latest: ${latest.regime == MarketRegime.trending ? "trending" : "ranging"}'
          '${latest.direction == null ? "" : ", ${latest.direction!.wireValue.toLowerCase()}"}.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: height,
            child: ClipRRect(
              borderRadius: AppRadius.pillShape,
              child: Row(
                children: [
                  for (final sample in history.samples)
                    Expanded(
                      child: Container(
                        color: sample.regime == MarketRegime.trending ? tokens.negative : tokens.positive,
                      ),
                    ),
                ],
              ),
            ),
          ),
          AppSpacing.gapMd,
          Row(
            children: [
              _LegendDot(color: tokens.positive, label: 'Ranging'),
              const SizedBox(width: AppSpacing.lg),
              _LegendDot(color: tokens.negative, label: 'Trending'),
              const Spacer(),
              Text(_directionGlyph(latest.direction), style: context.text.labelMedium),
              const SizedBox(width: AppSpacing.xs),
              Text(
                'Now: ${history.symbol ?? "--"} ${latest.regime == MarketRegime.trending ? "trending" : "ranging"}',
                style: context.text.labelMedium,
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _directionGlyph(RegimeDirection? direction) {
    switch (direction) {
      case RegimeDirection.up:
        return '▲';
      case RegimeDirection.down:
        return '▼';
      case RegimeDirection.flat:
        return '▬';
      case null:
        return '';
    }
  }
}

class _LegendDot extends StatelessWidget {
  const _LegendDot({required this.color, required this.label});

  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        const SizedBox(width: AppSpacing.sm),
        Text(label, style: context.text.labelMedium),
      ],
    );
  }
}
