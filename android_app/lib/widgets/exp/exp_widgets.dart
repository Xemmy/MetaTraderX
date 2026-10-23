import 'package:flutter/material.dart';

import '../../core/models/execute_order.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_typography.dart';
import '../../core/theme/theme_context.dart';

/// Building blocks of the experimental design (Settings > "Experimental
/// design (test)"). Every colour, radius and gap comes from the theme tokens,
/// so each follows the chosen design (Classic, Midnight, Carbon, Aurora) and
/// light/dark. Presentation only.

/// The hero surface: the design's gradient when it has one, else a plain
/// surface, with the hero radius and a hairline border.
class ExpHeroCard extends StatelessWidget {
  const ExpHeroCard({super.key, required this.child, this.padding = const EdgeInsets.all(AppSpacing.xl - 4)});

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        gradient: tokens.heroGradient,
        color: tokens.heroGradient == null ? tokens.surface : null,
        borderRadius: context.shape.heroRadius,
        border: Border.all(color: tokens.border),
      ),
      child: child,
    );
  }
}

/// One labelled figure. `--` is the caller's way of saying "unknown": it is
/// never rendered as a zero here.
class ExpStat {
  const ExpStat(this.label, this.value, {this.color});

  final String label;
  final String value;
  final Color? color;
}

/// A small raised tile holding one [ExpStat].
class ExpStatTile extends StatelessWidget {
  const ExpStatTile({super.key, required this.stat});

  final ExpStat stat;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: tokens.surfaceRaised.withValues(alpha: 0.7),
        borderRadius: context.shape.chipRadius,
        border: Border.all(color: tokens.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(stat.label, style: context.text.labelSmall),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              stat.value,
              style: context.text.titleSmall?.copyWith(color: stat.color, fontFeatures: AppTypography.numericFeatures),
            ),
          ),
        ],
      ),
    );
  }
}

/// A row of equal-width [ExpStatTile]s.
class ExpStatRow extends StatelessWidget {
  const ExpStatRow({super.key, required this.stats});

  final List<ExpStat> stats;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        for (var i = 0; i < stats.length; i++) ...[
          if (i > 0) const SizedBox(width: AppSpacing.sm),
          Expanded(child: ExpStatTile(stat: stats[i])),
        ],
      ],
    );
  }
}

/// The header every tab opens with in the experimental design: an icon, the
/// screen's name and one line saying what it is for, then up to three live
/// figures.
class ExpScreenHeader extends StatelessWidget {
  const ExpScreenHeader({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    this.stats = const [],
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final List<ExpStat> stats;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return ExpHeroCard(
      key: const Key('exp_screen_header'),
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(AppSpacing.sm),
                decoration: BoxDecoration(
                  color: tokens.fillOf(tokens.brand),
                  borderRadius: context.shape.chipRadius,
                  border: Border.all(color: tokens.strokeOf(tokens.brand)),
                ),
                child: Icon(icon, size: 20, color: tokens.brand),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: context.text.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                    Text(subtitle, style: context.text.labelMedium),
                  ],
                ),
              ),
            ],
          ),
          if (stats.isNotEmpty) ...[
            AppSpacing.gapMd,
            ExpStatRow(stats: stats),
          ],
        ],
      ),
    );
  }
}

/// BUY / SELL badge, tinted with the design's positive / negative.
class SidePill extends StatelessWidget {
  const SidePill({super.key, required this.side});

  final OrderSide side;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final color = side == OrderSide.sell ? tokens.negative : tokens.positive;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm, vertical: 2),
      decoration: BoxDecoration(
        color: tokens.fillOf(color),
        borderRadius: context.shape.chipRadius,
        border: Border.all(color: tokens.strokeOf(color)),
      ),
      child: Text(side.wireValue, style: context.text.labelSmall?.copyWith(color: color)),
    );
  }
}

/// A pill-shaped proportion bar. [fraction] is clamped to 0..1.
class ExpMeter extends StatelessWidget {
  const ExpMeter({super.key, required this.fraction, required this.color, this.height = 8});

  final double fraction;
  final Color color;
  final double height;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.pill),
      child: LinearProgressIndicator(
        value: fraction.clamp(0.0, 1.0),
        minHeight: height,
        color: color,
        backgroundColor: context.tokens.surfaceRaised,
      ),
    );
  }
}
