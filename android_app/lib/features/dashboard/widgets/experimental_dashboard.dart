import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/basket_status.dart';
import '../../../core/models/execute_order.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/format_money.dart';
import '../../../widgets/app_card.dart';
import '../providers/dashboard_providers.dart';
import 'strategy_deploys_card.dart';

/// TEST ONLY: the experimental Dashboard layout, shown instead of the block
/// layout while Settings > Dashboard > "Experimental design (test)" is on.
///
/// Presentation only. It reads the same `dashboardProvider` selects as the
/// classic cards, sends nothing, and changes no guard. Colours, radii and
/// spacing come from the theme tokens, so it follows the chosen design
/// (Classic, Midnight, Carbon, Aurora) and light/dark.
///
/// Unknown stays unknown: a figure the bridge has not reported renders as
/// `--`, never as a zero. Strategy deploys stay pinned on top, so a running
/// strategy's Stop button can never be hidden by a layout switch.
class ExperimentalDashboard extends ConsumerWidget {
  const ExperimentalDashboard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListView(
      padding: AppSpacing.pagePadding,
      children: const [
        StrategyDeploysCard(),
        _ExpHero(),
        AppSpacing.gapMd,
        _ExpRiskMeter(),
        AppSpacing.gapMd,
        _ExpPositions(),
      ],
    );
  }
}

class _ExpHero extends ConsumerWidget {
  const _ExpHero();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tokens;
    final (equity, balance, currency) = ref.watch(dashboardProvider.select((s) => (s.equity, s.balance, s.currency)));
    final floating = ref.watch(dashboardProvider.select((s) => s.basketStatus?.accountFloatingPnl));
    final ratio = ref.watch(dashboardProvider.select((s) => s.equityToBalancePercent));

    String money(double? v) => v == null ? '--' : formatMoney(v, currency);

    return Container(
      key: const Key('exp_hero'),
      padding: const EdgeInsets.all(AppSpacing.xl - 4),
      decoration: BoxDecoration(
        gradient: tokens.heroGradient,
        color: tokens.heroGradient == null ? tokens.surface : null,
        borderRadius: context.shape.heroRadius,
        border: Border.all(color: tokens.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('EQUITY', style: context.text.labelSmall),
          const SizedBox(height: 2),
          Text(
            money(equity),
            style: context.text.displaySmall?.copyWith(
              fontWeight: FontWeight.w700,
              fontFeatures: AppTypography.numericFeatures,
            ),
          ),
          if (floating != null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                '${floating > 0 ? '▲ +' : floating < 0 ? '▼ ' : ''}${formatMoney(floating, currency)} floating',
                style: context.text.titleSmall?.copyWith(
                  color: tokens.pnl(floating),
                  fontFeatures: AppTypography.numericFeatures,
                ),
              ),
            ),
          AppSpacing.gapLg,
          Row(
            children: [
              Expanded(child: _Tile(label: 'Balance', value: money(balance))),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: _Tile(
                  label: 'Floating',
                  value: money(floating),
                  color: floating == null ? null : tokens.pnl(floating),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(child: _Tile(label: 'Equity / balance', value: ratio == null ? '--' : '${ratio.toStringAsFixed(1)}%')),
            ],
          ),
        ],
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({required this.label, required this.value, this.color});

  final String label;
  final String value;
  final Color? color;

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
          Text(label, style: context.text.labelSmall),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              style: context.text.titleSmall?.copyWith(color: color, fontFeatures: AppTypography.numericFeatures),
            ),
          ),
        ],
      ),
    );
  }
}

/// Drawdown used against the EA's kill-switch ceiling. Only the live
/// kill-switch feeds it; with no armed guard it says `--`, not 0%.
class _ExpRiskMeter extends ConsumerWidget {
  const _ExpRiskMeter();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tokens;
    final ks = ref.watch(dashboardProvider.select((s) => s.basketStatus?.killSwitch));
    final known = ks != null && ks.isActive;
    final fraction = known ? ks.usedFraction.clamp(0.0, 1.0) : 0.0;
    final color = !known
        ? tokens.textSecondary
        : fraction >= 0.75
            ? tokens.negative
            : fraction >= 0.5
                ? tokens.brand
                : tokens.positive;

    return AppCard(
      key: const Key('exp_risk'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('Account risk', style: context.text.titleSmall),
              Text(
                known
                    ? '${ks.drawdownPercent.toStringAsFixed(1)}% of ${ks.maxDrawdownPercent.toStringAsFixed(0)}% kill-switch'
                    : '--',
                style: context.text.labelMedium,
              ),
            ],
          ),
          AppSpacing.gapSm,
          ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.pill),
            child: LinearProgressIndicator(
              value: fraction,
              minHeight: 8,
              color: color,
              backgroundColor: tokens.surfaceRaised,
            ),
          ),
        ],
      ),
    );
  }
}

class _ExpPositions extends ConsumerWidget {
  const _ExpPositions();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tokens;
    final currency = ref.watch(dashboardProvider.select((s) => s.currency));
    final basket = ref.watch(dashboardProvider.select((s) => s.basketStatus));

    if (basket == null) {
      return AppCard(
        key: const Key('exp_positions'),
        child: Text('The EA has not reported its positions yet.', style: context.text.bodySmall),
      );
    }
    final positions = basket.managedPositions;

    return AppCard(
      key: const Key('exp_positions'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('Open positions', style: context.text.titleSmall),
              Text('${positions.length}', style: context.text.labelMedium),
            ],
          ),
          if (positions.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.sm),
              child: Text('Nothing open.', style: context.text.bodySmall),
            )
          else
            for (final p in positions) ...[
              Divider(height: AppSpacing.lg * 2, color: tokens.border),
              _ExpPositionRow(position: p, currency: currency),
            ],
        ],
      ),
    );
  }
}

class _ExpPositionRow extends StatelessWidget {
  const _ExpPositionRow({required this.position, required this.currency});

  final BasketPosition position;
  final String? currency;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final side = position.direction;
    final sideColor = side == OrderSide.sell ? tokens.negative : tokens.positive;
    final volume = position.volume;
    return Row(
      children: [
        if (side != null)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm, vertical: 2),
            margin: const EdgeInsets.only(right: AppSpacing.sm),
            decoration: BoxDecoration(color: tokens.fillOf(sideColor), borderRadius: context.shape.chipRadius),
            child: Text(side.wireValue, style: context.text.labelSmall?.copyWith(color: sideColor)),
          ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(position.symbol, style: context.text.titleSmall),
              Text(
                [
                  if (volume != null) '${volume.toStringAsFixed(2)} lots',
                  position.sl == null ? 'no SL' : 'SL set',
                ].join(' · '),
                style: context.text.labelMedium,
              ),
            ],
          ),
        ),
        Text(
          formatMoney(position.floatingPnl, currency),
          style: context.text.titleSmall?.copyWith(
            color: tokens.pnl(position.floatingPnl),
            fontFeatures: AppTypography.numericFeatures,
          ),
        ),
      ],
    );
  }
}
