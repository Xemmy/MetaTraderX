import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/basket_status.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/format_money.dart';
import '../../../widgets/app_card.dart';
import '../../../widgets/exp/exp_widgets.dart';
import '../../../widgets/live_flash.dart';
import '../providers/dashboard_providers.dart';

/// TEST ONLY: the experimental Dashboard's three headline blocks, swapped in
/// for the classic Equity, Risk and Open positions blocks while Settings >
/// "Experimental design (test)" is on.
///
/// Only those three are replaced. Every other Dashboard block -- connection,
/// accounts, Automation (Global Basket Breakeven, Trail Past Breakeven,
/// Manual TP Guard, Auto-Strategy), Quick trade, Bank partial, Live monitor
/// and the pinned Strategy deploys -- stays exactly as it is, so switching
/// designs never removes a control. Customize still reorders, hides and
/// re-adds all of them.
///
/// Presentation only. It reads the same `dashboardProvider` selects as the
/// classic cards, sends nothing, and changes no guard. Colours, radii and
/// spacing come from the theme tokens, so it follows the chosen design
/// (Classic, Midnight, Carbon, Aurora) and light/dark.
///
/// Unknown stays unknown: a figure the bridge has not reported renders as
/// `--`, never as a zero.
class ExpHero extends ConsumerWidget {
  const ExpHero({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tokens;
    final (equity, balance, currency) = ref.watch(dashboardProvider.select((s) => (s.equity, s.balance, s.currency)));
    final floating = ref.watch(dashboardProvider.select((s) => s.basketStatus?.accountFloatingPnl));
    final ratio = ref.watch(dashboardProvider.select((s) => s.equityToBalancePercent));
    // Switching account swaps the figure rather than moving it.
    final accountId = ref.watch(dashboardProvider.select((s) => s.selectedAccountId));

    String money(double? v) => v == null ? '--' : formatMoney(v, currency);

    return ExpHeroCard(
      key: const Key('exp_hero'),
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
              child: LiveFlash(
                value: floating,
                identity: accountId,
                child: Text(
                  '${floating > 0 ? '▲ +' : floating < 0 ? '▼ ' : ''}${formatMoney(floating, currency)} floating',
                  style: context.text.titleSmall?.copyWith(
                    color: tokens.pnl(floating),
                    fontFeatures: AppTypography.numericFeatures,
                  ),
                ),
              ),
            ),
          AppSpacing.gapLg,
          ExpStatRow(
            stats: [
              ExpStat('Balance', money(balance)),
              ExpStat('Floating', money(floating), color: floating == null ? null : tokens.pnl(floating)),
              ExpStat('Equity / balance', ratio == null ? '--' : '${ratio.toStringAsFixed(1)}%'),
            ],
          ),
        ],
      ),
    );
  }
}

/// Drawdown used against the EA's kill-switch ceiling. Only the live
/// kill-switch feeds it; with no armed guard it says `--`, not 0%.
class ExpRiskMeter extends ConsumerWidget {
  const ExpRiskMeter({super.key});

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
              Flexible(
                child: Text(
                  known
                      ? '${ks.drawdownPercent.toStringAsFixed(1)}% of ${ks.maxDrawdownPercent.toStringAsFixed(0)}% kill-switch'
                      : '--',
                  style: context.text.labelMedium,
                  textAlign: TextAlign.end,
                ),
              ),
            ],
          ),
          AppSpacing.gapSm,
          ExpMeter(fraction: fraction, color: color),
        ],
      ),
    );
  }
}

class ExpPositions extends ConsumerWidget {
  const ExpPositions({super.key});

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
    // Rows list the EA's own legs; the header and the summary line count
    // everything that is open or resting, so hand-opened trades and pending
    // orders are never reported as "nothing open" (the classic working-set
    // card already counted all three).
    final positions = basket.managedPositions;
    final handOpened = basket.unmanagedPositions.length;
    final pendings = basket.pendingOrders.length;
    final handLabel = '$handOpened${basket.unmanagedTruncated ? '+' : ''}';
    final pendingLabel = '$pendings${basket.pendingTruncated ? '+' : ''}';
    final total = positions.length + handOpened;
    final nothingAtAll = positions.isEmpty && handOpened == 0 && pendings == 0;

    return AppCard(
      key: const Key('exp_positions'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('Open positions', style: context.text.titleSmall),
              Text('$total${basket.unmanagedTruncated ? '+' : ''}', style: context.text.labelMedium),
            ],
          ),
          if (nothingAtAll)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.sm),
              child: Text('Nothing open and nothing resting.', style: context.text.bodySmall),
            )
          else ...[
            for (final p in positions) ...[
              Divider(height: AppSpacing.lg * 2, color: tokens.border),
              _ExpPositionRow(position: p, currency: currency),
            ],
            if (handOpened > 0 || pendings > 0)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.sm),
                child: Text(
                  [
                    if (positions.isEmpty) 'No EA-managed positions',
                    if (handOpened > 0) 'Hand-opened $handLabel',
                    if (pendings > 0) 'Pending $pendingLabel',
                  ].join(' · '),
                  key: const Key('exp_positions_other'),
                  style: context.text.bodySmall?.copyWith(color: tokens.textSecondary),
                ),
              ),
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
    final volume = position.volume;
    return Row(
      children: [
        if (side != null)
          Padding(
            padding: const EdgeInsets.only(right: AppSpacing.sm),
            child: SidePill(side: side),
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
