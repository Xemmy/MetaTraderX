import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/account_snapshot.dart';
import '../../../core/models/basket_status.dart';
import '../../../core/models/market_regime.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/settings/feature_flags_providers.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/format_money.dart';
import '../../../core/utils/session_trade_stats.dart';
import '../../../widgets/app_card.dart';
import '../../../widgets/app_section_card.dart';
import '../../../widgets/charts/gradient_line_chart.dart';
import '../../../widgets/charts/ring_progress_chart.dart';
import '../../../widgets/charts/segmented_bar_chart.dart';
import '../../../widgets/pnl_text.dart';
import '../../../widgets/status_pill.dart';
import '../providers/dashboard_providers.dart';
import '../widgets/connection_status_badge.dart';
import '../widgets/feature_info_icon.dart';
import '../widgets/market_sessions_card.dart';

/// Dashboard tab: the answer to "is my account okay right now?", read top to
/// bottom -- how much money is there and which way it is moving, how much of
/// the drawdown ceiling that has eaten, what is actually open, what it is
/// spread across, and what the EA is armed to do unattended.
///
/// Every figure appears exactly once. Balance and equity used to render three
/// times each (an account card, a ring legend, and a metrics panel), margin
/// twice, and the broker name three times including a card of its own -- the
/// tab is now the single place each is stated.
///
/// Two readings are deliberately conservative. A drawdown the bridge has not
/// reported yet renders as `--` in a neutral ring rather than a green zero,
/// because "unknown" and "you have used none of it" are not the same claim.
/// And what used to be labelled "Margin level" is now stated as what it
/// actually is -- see [AccountSnapshot.equityToBalancePercent].
///
/// Emergency Actions & Basket Control live on the Positions tab instead, next
/// to the positions they act on. Strategy selection lives on Execution; the
/// Automation card here is a pair of master switches, not a strategy picker.
///
/// Sections are separate [ConsumerWidget]s watching narrow `select`s rather
/// than one widget watching the whole provider, so an inbound tick only
/// rebuilds the block whose numbers actually moved.
class DashboardTab extends ConsumerWidget {
  const DashboardTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accountCount = ref.watch(dashboardProvider.select((s) => s.accounts.length));
    final showAlerts = ref.watch(featureFlagsProvider.select((f) => f.showAlerts));
    final showMarketSessions = ref.watch(featureFlagsProvider.select((f) => f.showMarketSessions));

    return SafeArea(
      child: ListView(
        padding: AppSpacing.pagePadding,
        children: [
          const _ConnectionHeader(),
          AppSpacing.gapLg,
          // Nothing connected yet: say so once, in place of every block below
          // that would otherwise be a screen of dashes.
          if (accountCount == 0)
            const AppCard(child: _waitingForAccount)
          else ...[
            // One account needs no picker -- the hero below already states its
            // equity, and the AppBar dropdown can still switch. The hub earns
            // its 108px only when there is a comparison to make.
            if (accountCount >= 2) ...[
              const _AccountHub(),
              AppSpacing.gapLg,
            ],
            const _EquityHero(),
            AppSpacing.gapMd,
            const _RiskCard(),
            if (showAlerts) ...[
              AppSpacing.gapMd,
              const _SmartNudge(),
            ],
            AppSpacing.gapMd,
            const _WorkingSetCard(),
            AppSpacing.gapMd,
            const _ExposureCard(),
            // Market context rather than account state, so it sits after
            // the position/exposure cards and before what the EA is armed
            // to do unattended.
            if (showMarketSessions) ...[
              AppSpacing.gapMd,
              const MarketSessionsCard(),
            ],
            AppSpacing.gapLg,
            const _AutomationCard(),
          ],
          AppSpacing.gapXl,
        ],
      ),
    );
  }
}

/// Kept as a named widget so the string stays in one place -- `widget_test`
/// anchors the disconnected dashboard on it.
const _waitingForAccount = Text('Waiting for a connected account...');

/// Connection health, and latency when the trader has asked to see it.
class _ConnectionHeader extends ConsumerWidget {
  const _ConnectionHeader();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (status, error, latency) = ref.watch(
      dashboardProvider.select((s) => (s.connectionStatus, s.lastConnectionError, s.latencyMs)),
    );
    final showLatency = ref.watch(featureFlagsProvider.select((f) => f.showNetworkLatency));

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        ConnectionStatusBadge(
          status: status,
          lastError: error,
          onReconnect: ref.read(dashboardProvider.notifier).reconnectNow,
        ),
        if (showLatency)
          Text(
            latency == null ? 'Latency: -- ms' : 'Latency: $latency ms',
            style: context.text.labelMedium?.copyWith(fontFeatures: AppTypography.numericFeatures),
          ),
      ],
    );
  }
}

/// Scrollable row of per-account cards -- tap one to make it the active
/// account for every other tab (Execution/Positions/Activity all read the
/// same `selectedAccountId`).
///
/// Only rendered with two or more accounts; see [DashboardTab].
class _AccountHub extends ConsumerWidget {
  const _AccountHub();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accounts = ref.watch(dashboardProvider.select((s) => s.accounts));
    final selectedId = ref.watch(dashboardProvider.select((s) => s.selectedAccountId));
    final entries = accounts.entries.toList()..sort((a, b) => a.key.compareTo(b.key));

    return SizedBox(
      height: 108,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: entries.length,
        separatorBuilder: (_, __) => const SizedBox(width: AppSpacing.sm),
        itemBuilder: (context, index) {
          final entry = entries[index];
          return _AccountCard(
            accountId: entry.key,
            snapshot: entry.value,
            selected: entry.key == selectedId,
            onTap: () => ref.read(dashboardProvider.notifier).selectAccount(entry.key),
          );
        },
      ),
    );
  }
}

class _AccountCard extends StatelessWidget {
  const _AccountCard({required this.accountId, required this.snapshot, required this.selected, required this.onTap});

  final String accountId;
  final AccountSnapshot snapshot;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final ratio = snapshot.equityToBalancePercent;

    return SizedBox(
      width: 168,
      child: Card(
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.cardShape,
          side: BorderSide(
            color: selected ? tokens.brand : tokens.border,
            width: selected ? AppStroke.emphasis : AppStroke.hairline,
          ),
        ),
        child: InkWell(
          borderRadius: AppRadius.cardShape,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  snapshot.displayLabel(accountId),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.text.labelLarge?.copyWith(color: selected ? tokens.brand : null),
                ),
                _AccountCardRow(label: 'Bal', value: snapshot.balance?.toStringAsFixed(2) ?? '--'),
                _AccountCardRow(label: 'Eq', value: snapshot.equity?.toStringAsFixed(2) ?? '--'),
                _AccountCardRow(label: 'Eq/Bal', value: ratio == null ? '--' : '${ratio.toStringAsFixed(0)}%'),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AccountCardRow extends StatelessWidget {
  const _AccountCardRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(label, style: context.text.labelSmall),
        Text(
          value,
          style: context.text.bodySmall?.copyWith(
            color: context.tokens.textPrimary,
            fontFeatures: AppTypography.numericFeatures,
          ),
        ),
      ],
    );
  }
}

/// Equity, what is floating against it, what it started the session from, and
/// the shape of the session so far.
///
/// The hero because it is the question the tab exists to answer: am I okay?
/// Floating P&L is `BasketStatusPayload.accountFloatingPnl` -- every leg,
/// managed and hand-opened -- because a trader's exposure does not care which
/// magic number opened a position.
class _EquityHero extends ConsumerWidget {
  const _EquityHero();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (equity, balance, currency) = ref.watch(
      dashboardProvider.select((s) => (s.equity, s.balance, s.currency)),
    );
    final floating = ref.watch(dashboardProvider.select((s) => s.basketStatus?.accountFloatingPnl));
    final history = ref.watch(dashboardProvider.select((s) => s.equityHistory));
    final stats = SessionTradeStats.from(ref.watch(dashboardProvider.select((s) => s.recentTradeUpdates)));

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('EQUITY', style: context.text.labelSmall),
          const SizedBox(height: 2),
          Text(
            equity == null ? '--' : formatMoney(equity, currency),
            style: context.text.displaySmall,
          ),
          if (floating != null) ...[
            const SizedBox(height: 2),
            Row(
              children: [
                PnlText(
                  floating,
                  currency: currency,
                  style: context.text.titleSmall?.copyWith(fontFeatures: AppTypography.numericFeatures),
                ),
                const SizedBox(width: AppSpacing.sm),
                Text('floating · all legs', style: context.text.labelMedium),
              ],
            ),
          ],
          AppSpacing.gapMd,
          Row(
            children: [
              Expanded(
                child: _HeroFigure(
                  label: 'BALANCE',
                  value: balance == null ? '--' : formatMoney(balance, currency),
                ),
              ),
              Expanded(
                child: _HeroFigure(
                  label: 'REALIZED (SESSION)',
                  // A window with nothing closed in it has no realized figure
                  // to state -- 0.00 would read as "you broke even today".
                  value: stats.hasClosedTrades ? formatMoney(stats.realizedPnl, currency) : '--',
                  valueColor: stats.hasClosedTrades ? context.tokens.pnl(stats.realizedPnl) : null,
                  caption: stats.hasClosedTrades ? '${stats.closedCount} closed' : null,
                ),
              ),
            ],
          ),
          if (history.values.length >= 2) ...[
            AppSpacing.gapMd,
            GradientLineChart(
              values: history.values,
              // Coloured by the direction of the whole retained window, not
              // by the latest tick -- the curve is about the session.
              color: context.tokens.pnl(history.change ?? 0),
            ),
            const SizedBox(height: 2),
            Text('This session only — not stored between launches.', style: context.text.labelSmall),
          ],
        ],
      ),
    );
  }
}

/// A supporting label/figure inside the hero, subordinate to the equity
/// number above it.
class _HeroFigure extends StatelessWidget {
  const _HeroFigure({required this.label, required this.value, this.valueColor, this.caption});

  final String label;
  final String value;
  final Color? valueColor;
  final String? caption;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: context.text.labelSmall),
        Text(
          value,
          style: context.text.titleSmall?.copyWith(
            color: valueColor,
            fontFeatures: AppTypography.numericFeatures,
          ),
        ),
        if (caption != null) Text(caption!, style: context.text.labelSmall),
      ],
    );
  }
}

/// Drawdown against its ceiling, as a ring -- a "proportion of a limit
/// consumed" reading, which is what a ring says at a glance and a bare number
/// does not.
///
/// There used to be a second, concentric "Margin level" ring here scaled
/// against an arbitrary 1000%. The figure behind it is equity over balance,
/// not MT5 margin level, so it sat near 100% permanently and the ring read as
/// ~10% filled forever. It is now stated once, as itself, beside the ring.
class _RiskCard extends ConsumerWidget {
  const _RiskCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tokens;
    final risk = ref.watch(dashboardProvider.select((s) => s.strategyRecommendation?.risk));
    final ratio = ref.watch(dashboardProvider.select((s) => s.equityToBalancePercent));

    final max = risk?.maxAccountDrawdownPercent;
    final used = risk?.usedDrawdownPercent;

    // An unreported drawdown is NOT a drawdown of zero. Collapsing it to 0.0
    // and colouring that green told the trader their risk budget was intact
    // when the app simply had not been told. Unknown stays grey and reads
    // '--' until a REGIME_SNAPSHOT actually arrives (DashboardNotifier's
    // refreshRiskReading asks for one on the Dashboard's behalf).
    final known = max != null && used != null && max > 0;
    final proportion = known ? used / max : 0.0;
    final drawdownColor = !known
        ? tokens.textSecondary
        : proportion >= 0.75
            ? tokens.negative
            : proportion >= 0.5
                ? tokens.brand
                : tokens.positive;

    return AppCard(
      child: Row(
        children: [
          RingProgressChart(
            size: 124,
            stroke: 10,
            rings: [
              RingSpec(
                value: known ? used : 0,
                max: known ? max : 100,
                color: drawdownColor,
                label: 'Drawdown used',
              ),
            ],
            center: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  known ? '${(max - used).toStringAsFixed(1)}%' : '--',
                  style: context.text.titleLarge?.copyWith(fontFeatures: AppTypography.numericFeatures),
                ),
                Text('headroom', style: context.text.labelSmall),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.lg),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _RiskLegend(
                  label: 'DRAWDOWN USED',
                  value: known ? '${used.toStringAsFixed(1)}% of ${max.toStringAsFixed(0)}%' : '--',
                  color: drawdownColor,
                ),
                AppSpacing.gapMd,
                _RiskLegend(
                  label: 'EQUITY / BALANCE',
                  value: ratio == null ? '--' : '${ratio.toStringAsFixed(1)}%',
                  color: ratio == null ? tokens.textSecondary : tokens.pnl(ratio - 100),
                ),
                if (!known) ...[
                  AppSpacing.gapSm,
                  Text('Waiting on the bridge for this account\'s risk read.', style: context.text.labelSmall),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _RiskLegend extends StatelessWidget {
  const _RiskLegend({required this.label, required this.value, required this.color});

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: context.text.labelSmall),
        Text(
          value,
          style: context.text.titleSmall?.copyWith(
            color: color,
            fontFeatures: AppTypography.numericFeatures,
          ),
        ),
      ],
    );
  }
}

/// What is actually working right now: the EA's own positions, the trader's
/// hand-opened ones, and orders still resting at the broker.
///
/// Managed and hand-opened are counted separately because the app treats them
/// separately everywhere else -- PANIC only ever reaches the EA's own, so a
/// single merged number would overstate what "close everything" closes.
class _WorkingSetCard extends ConsumerWidget {
  const _WorkingSetCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final basket = ref.watch(dashboardProvider.select((s) => s.basketStatus));

    if (basket == null) {
      return AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('WORKING NOW', style: context.text.labelSmall),
            AppSpacing.gapXs,
            Text('The EA has not reported its positions yet.', style: context.text.bodySmall),
          ],
        ),
      );
    }

    final managed = basket.managedPositions.length;
    final unmanaged = basket.unmanagedPositions.length;
    final pending = basket.pendingOrders.length;

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('WORKING NOW', style: context.text.labelSmall),
          AppSpacing.gapSm,
          if (managed == 0 && unmanaged == 0 && pending == 0)
            Text('Nothing open and nothing resting.', style: context.text.bodySmall)
          else
            Row(
              children: [
                Expanded(child: _CountFigure(label: 'EA POSITIONS', value: '$managed')),
                if (unmanaged > 0)
                  Expanded(
                    child: _CountFigure(
                      label: 'HAND-OPENED',
                      // Same floor-not-total treatment as PENDING below: the EA
                      // caps how many unmanaged positions one frame reports
                      // (InpMaxUnmanagedReported), and says so when it has.
                      value: basket.unmanagedTruncated ? '$unmanaged+' : '$unmanaged',
                    ),
                  ),
                Expanded(
                  child: _CountFigure(
                    label: 'PENDING',
                    // The EA caps this list, and says so when it has. A capped
                    // count is a floor, not a total, so it is not stated as one.
                    value: basket.pendingTruncated ? '$pending+' : '$pending',
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

class _CountFigure extends StatelessWidget {
  const _CountFigure({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: context.text.labelSmall),
        Text(
          value,
          style: context.text.titleMedium?.copyWith(fontFeatures: AppTypography.numericFeatures),
        ),
      ],
    );
  }
}

/// How the account's risk is spread across symbols.
class _ExposureCard extends ConsumerWidget {
  const _ExposureCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final entries = ref.watch(dashboardProvider.select((s) => s.exposureBySymbol)).values.toList();
    // The bridge computes these totals from the EA's own BASKET_STATUS
    // positions list, which is the SAME frame the HAND-OPENED count above can
    // truncate (InpMaxUnmanagedReported). A truncated frame under-reports
    // lots and $ at risk here too, so the same floor-not-total warning has to
    // repeat on this card rather than being assumed obvious from the other.
    final truncated = ref.watch(dashboardProvider.select((s) => s.basketStatus?.unmanagedTruncated ?? false));

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('EXPOSURE BY SYMBOL', style: context.text.labelSmall),
              if (entries.isNotEmpty)
                Text(
                  '${entries.fold<double>(0, (s, e) => s + e.activeRiskUsd).toStringAsFixed(0)}'
                  '${truncated ? '+' : ''} at risk',
                  style: context.text.labelMedium?.copyWith(fontFeatures: AppTypography.numericFeatures),
                ),
            ],
          ),
          if (truncated) ...[
            AppSpacing.gapXs,
            Text(
              'Some hand-opened positions are not counted here — see the Positions tab.',
              style: context.text.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          AppSpacing.gapMd,
          if (entries.isEmpty)
            Text('Nothing open on any symbol.', style: context.text.bodySmall)
          else
            SegmentedBarChart(
              // Proportioned by money at risk, but labelled with lots: risk
              // is what the bar is comparing, lots is what the trader
              // recognises the position by.
              segments: [for (final e in entries) (label: e.symbol, value: e.activeRiskUsd)],
              // Summed over the segment's own sources rather than matched on
              // its label, so the folded "Other" bucket states the lots of
              // every symbol inside it instead of rendering blank.
              trailingOf: (segment) {
                final lots = entries
                    .where((e) => segment.sources.contains(e.symbol))
                    .fold<double>(0, (sum, e) => sum + e.openLots);
                return '${lots.toStringAsFixed(2)} lots';
              },
            ),
        ],
      ),
    );
  }
}

/// An inline contextual alert, drawn from the regime and risk readings the
/// app already has.
///
/// Shows nothing at all when there is nothing worth saying -- a nudge card
/// that is always present stops being read.
class _SmartNudge extends ConsumerWidget {
  const _SmartNudge();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tokens;
    final regime = ref.watch(dashboardProvider.select((s) => s.marketRegime));
    final risk = ref.watch(dashboardProvider.select((s) => s.strategyRecommendation?.risk));

    final String message;
    final Color accent;

    final used = risk?.usedDrawdownPercent;
    final max = risk?.maxAccountDrawdownPercent;

    if (used != null && max != null && max > 0 && used / max >= 0.75) {
      message = 'You have used ${used.toStringAsFixed(1)}% of your ${max.toStringAsFixed(0)}% '
          'drawdown ceiling. If the EA trips the hard limit it hedges rather than closing out.';
      accent = tokens.negative;
    } else if (regime != null && regime.regime == MarketRegime.trending) {
      message = '${regime.symbol} is trending, with ADX at ${regime.adx.toStringAsFixed(1)}. '
          'Grid deploys are blocked while a market trends.';
      accent = tokens.brand;
    } else {
      return const SizedBox.shrink();
    }

    return Container(
      padding: AppSpacing.cardPadding,
      decoration: BoxDecoration(
        color: tokens.fillOf(accent),
        border: Border.all(color: tokens.strokeOf(accent)),
        borderRadius: AppRadius.cardShape,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.auto_awesome, size: 18, color: accent),
          const SizedBox(width: AppSpacing.md),
          Expanded(child: Text(message, style: context.text.bodySmall)),
        ],
      ),
    );
  }
}

/// The two account-wide master switches, in one card.
///
/// They were two full titled cards carrying ~50 lines of inline explainer
/// prose between them, which is most of a screen for two booleans. The prose
/// has not been cut -- it moved into the constants below and is still one tap
/// away on each row's info icon.
class _AutomationCard extends ConsumerWidget {
  const _AutomationCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final connected = ref.watch(
      dashboardProvider.select((s) => s.connectionStatus == WebSocketConnectionStatus.connected),
    );
    final breakevenEnabled = ref.watch(dashboardProvider.select((s) => s.globalBreakevenEnabled));
    final breakevenLocked = ref.watch(dashboardProvider.select((s) => s.basketStatus?.breakevenLocked ?? false));
    final breakevenTrailEnabled = ref.watch(dashboardProvider.select((s) => s.globalBreakevenTrailEnabled));
    final breakevenTrailStepPips = ref.watch(dashboardProvider.select((s) => s.globalBreakevenTrailStepPips));
    // The SCOPE-AWARE figure, not totalFloatingPnl: this row is about Global
    // Basket Breakeven, and that feature arms on the profit across the
    // positions its sweep can actually reach. Showing the narrower number here
    // is what made an enabled-but-never-firing lock unexplainable -- the P/L on
    // screen was not the P/L being compared to the threshold.
    final basketPnl =
        ref.watch(dashboardProvider.select((s) => s.basketStatus?.effectiveBasketFloatingPnl));
    final breakevenThreshold =
        ref.watch(dashboardProvider.select((s) => s.basketStatus?.breakevenThresholdMoney));
    final currency = ref.watch(dashboardProvider.select((s) => s.currency));
    final basketScope = ref.watch(
      dashboardProvider.select((s) => s.basketStatus?.basketScope ?? BasketCommandScope.eaOnly),
    );
    final autoStrategy = ref.watch(dashboardProvider.select((s) => s.autoStrategyActive));
    final notifier = ref.read(dashboardProvider.notifier);

    return AppSectionCard(
      title: 'Automation',
      child: Column(
        children: [
          _AutomationRow(
            title: 'Global Basket Breakeven',
            info: const FeatureInfoIcon(
              title: 'Global Basket Breakeven',
              explanation: _breakevenExplanation,
              example: _breakevenExample,
            ),
            status: breakevenEnabled ? (breakevenLocked ? 'Locked' : 'Armed') : 'Off',
            // Names the threshold and the scope, not just the running total. An
            // "Armed" row showing a P/L with nothing to compare it against left
            // the trader unable to tell a feature that is waiting from one that
            // is ignoring their trades.
            detail: basketPnl == null
                ? 'Locks every winning leg at fee-inclusive breakeven once total profit crosses your threshold.'
                : breakevenThreshold == null
                    ? 'Basket floating P/L: ${formatMoney(basketPnl, currency)}'
                    : 'Arms at ${formatMoney(breakevenThreshold, currency)} across positions '
                        '${basketScope.describeTargets} — now ${formatMoney(basketPnl, currency)}',
            enabled: breakevenEnabled,
            onChanged: connected ? notifier.setGlobalBreakeven : null,
          ),
          const Divider(height: AppSpacing.xl),
          _AutomationRow(
            title: 'Trail Past Breakeven',
            info: const FeatureInfoIcon(
              title: 'Trail Past Breakeven',
              explanation: _breakevenTrailExplanation,
              example: _breakevenTrailExample,
            ),
            status: !breakevenEnabled
                ? 'Needs Breakeven'
                : breakevenTrailEnabled
                    ? 'Armed'
                    : 'Off',
            // Inert without the base lock on, so the row says so instead of
            // just going quiet -- same reasoning as the threshold/scope
            // detail above: an armed-but-not-yet-doing-anything switch must
            // be explained, not left to look broken.
            detail: !breakevenEnabled
                ? 'Turn on Global Basket Breakeven first -- this only trails a leg that has already locked.'
                : breakevenTrailStepPips == null
                    ? 'Keeps tightening each locked leg\'s stop as price runs further, in fixed pip steps.'
                    : 'Moves a locked leg\'s stop again every '
                        '${breakevenTrailStepPips % 1 == 0 ? breakevenTrailStepPips.toStringAsFixed(0) : breakevenTrailStepPips.toStringAsFixed(1)} '
                        'pips of further favorable movement.',
            enabled: breakevenTrailEnabled,
            onChanged: connected && breakevenEnabled ? notifier.setGlobalBreakevenTrail : null,
          ),
          const Divider(height: AppSpacing.xl),
          _AutomationRow(
            title: 'Auto-Strategy',
            info: const FeatureInfoIcon(
              title: 'Auto-Strategy',
              explanation: _autoStrategyExplanation,
              example: _autoStrategyExample,
            ),
            status: autoStrategy ? 'Armed' : 'Off',
            detail: autoStrategy
                ? 'Dormant grid activation, VWAP Fade watching and staggered fills are live.'
                : 'Dormant grids and standing VWAP Fade deploys stay paused. Manual orders are unaffected.',
            enabled: autoStrategy,
            onChanged: connected ? notifier.setAutoStrategy : null,
          ),
        ],
      ),
    );
  }
}

/// One switch row: name, state pill, one line of what it currently means.
class _AutomationRow extends StatelessWidget {
  const _AutomationRow({
    required this.title,
    required this.info,
    required this.status,
    required this.detail,
    required this.enabled,
    required this.onChanged,
  });

  final String title;
  final Widget info;
  final String status;
  final String detail;
  final bool enabled;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Flexible(child: Text(title, style: context.text.titleSmall)),
                  info,
                  const SizedBox(width: AppSpacing.xs),
                  StatusPill(label: status, accent: enabled ? tokens.positive : tokens.textSecondary),
                ],
              ),
              AppSpacing.gapXs,
              Text(detail, style: context.text.bodySmall),
            ],
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Switch(value: enabled, onChanged: onChanged),
      ],
    );
  }
}

// Explainer copy for the Automation rows' info icons. Held at file scope so
// the widget tree above stays readable -- these used to sit inline in the
// build method, where ~50 lines of prose separated one switch from the next.

const _breakevenExplanation =
    'Tracks total floating profit (P&L + swap + accrued commission) across every '
    'position this EA owns, spanning every group and tranche. Once total profit '
    'crosses your threshold, every currently-winning leg\'s stop loss moves to its '
    'own fee-inclusive breakeven (entry + spread + commission + swap + a small '
    'buffer). Legs still underwater are left alone -- they\'re what the basket\'s '
    'aggregate profit is currently carrying. The lock re-arms once profit gives '
    'back more than half the threshold.';

const _breakevenExample =
    'Threshold \$50. Three legs open: +\$80, +\$20, -\$15 (total +\$85, armed). '
    'The two winning legs get their SL moved to breakeven; the -\$15 leg is left '
    'alone. If total profit later drops below \$25 (half of \$50), the lock re-arms '
    'and can trigger again on the next crossing.';

const _breakevenTrailExplanation =
    'Extends Global Basket Breakeven: once a leg\'s stop has already been locked '
    'to its own fee-inclusive breakeven, this keeps tightening that same stop as '
    'price continues to run in its favor, using the identical fee-inclusive offset '
    '(spread + commission + swap + buffer) but measured from the current price '
    'instead of the entry price.\n\n'
    'It only ever moves the stop in whole pip steps, and only once price has moved '
    'far enough to clear a full step -- never continuously. That keeps the number '
    'of stop modifications low on purpose, so it does not read as hyperactive '
    'stop-loss churn to your broker or liquidity provider. It never widens a stop, '
    'and it never touches a leg that has not reached its own breakeven yet.';

const _breakevenTrailExample =
    'Step size 5 pips. A leg locks to breakeven at 1.1000. Price runs to 1.1006 -- '
    'more than one step past 1.1000 -- so the stop moves to roughly 1.1005 (one '
    'step, fee-inclusive offset applied). Price then drifts between 1.1005 and '
    '1.1008 without clearing another full 5-pip step: the stop does not move '
    'again until it does.';

const _autoStrategyExplanation =
    'This is the ONE Auto-Strategy control -- a single account-wide master switch '
    'on the EA, not a strategy picker. You still choose Manual, Grid or VWAP Fade '
    'yourself on the Execution tab, exactly as before, whether this is on or off.\n\n'
    'What it gates is every entry the EA would take LATER, on its own, without you '
    'pressing anything. An entry that fills the moment you submit it is never '
    'affected. While the switch is off, the EA still accepts and remembers those '
    'deploys -- it just never acts on them.\n\n'
    'The deferred entries you can create from this app:\n'
    '1. Dormant grids (Distance-Aware Grid Deployment Guard): activates a Grid that '
    'came back Dormant/Pending once price reaches its range and the trend clears.\n'
    '2. VWAP Fade\'s standing entry signal: keeps watching every closed candle for '
    'its fade entry.\n'
    '3. Staggered/TWAP execution: slices a market-order grid leg into smaller fills '
    'over time instead of one shot.\n\n'
    'The same switch also gates two further strategies the EA carries, Envelopes and '
    'Trend. This build ships no deploy form for either, so nothing on your phone can '
    'arm them -- they are listed only so the switch\'s scope is not understated.\n\n'
    'Switching this off immediately cancels any in-flight staggered execution queue, '
    'but never touches positions already open, and never closes anything.\n\n'
    'How to use it: deploy your strategy from the Execution tab first, then come '
    'back here and turn this on if you want its dormant/standing behavior to run '
    'unattended. Leave it off if you\'d rather every entry happen only when you '
    'explicitly submit it.';

const _autoStrategyExample =
    'Example 1 -- Grid: you deploy a Grid while the market is trending, so it comes '
    'back Dormant/Pending. With Auto-Strategy ON, the EA activates it on its own the '
    'moment price reaches your range and ADX drops back below threshold. With it '
    'OFF, that grid just sits dormant forever, no matter what price does, until you '
    'turn the switch on.\n\n'
    'Example 2 -- VWAP Fade: you deploy it (a standing watcher, not a one-shot '
    'order). With Auto-Strategy OFF, the EA holds the deploy but never evaluates its '
    'entry signal. Turn it ON and the EA starts checking every closed candle for the '
    'fade condition.\n\n'
    'Example 3 -- Market order: you place a plain Market Order on the Execution '
    'tab. It fills immediately either way -- this switch has no effect on it.';
