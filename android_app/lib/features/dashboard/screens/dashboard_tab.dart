import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../widgets/first_run_checklist.dart';
import '../../../core/feedback/app_haptics.dart';
import '../../../core/layout/block_layout.dart';
import '../../../core/layout/block_layout_providers.dart';
import '../../../core/models/account_snapshot.dart';
import '../../../core/models/basket_status.dart';
import '../../../core/models/ea_config.dart';
import '../../../core/models/set_ea_config.dart';
import '../../../core/models/market_regime.dart';
import '../../../core/models/set_global_breakeven_trail.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/settings/feature_flags_providers.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/format_money.dart';
import '../../../core/utils/session_trade_stats.dart';
import '../../../widgets/app_card.dart';
import '../../../widgets/split_figure.dart';
import '../../../widgets/app_section_card.dart';
import '../../../widgets/charts/gradient_line_chart.dart';
import '../../../widgets/charts/ring_progress_chart.dart';
import '../../../widgets/charts/segmented_bar_chart.dart';
import '../../../widgets/live_flash.dart';
import '../../../widgets/view_memory.dart';
import '../../../widgets/pnl_text.dart';
import '../../../widgets/blocks/block_renderer.dart';
import '../../../widgets/status_pill.dart';
import '../providers/dashboard_providers.dart';
import '../dashboard_blocks.dart';
import '../widgets/accounts_block.dart';
import '../widgets/command_queue_indicator.dart';
import '../../settings/widgets/breakeven_trail_section.dart';
import '../../settings/widgets/ea_tuning_section.dart';
import '../../settings/widgets/manual_tp_guard_section.dart';
import '../widgets/automation_edit_sheet.dart';
import '../widgets/experimental_dashboard.dart';
import '../widgets/bank_partial_card.dart';
import '../widgets/live_monitor_card.dart';
import '../widgets/quick_trade_card.dart';
import '../widgets/strategy_deploys_card.dart';
import '../widgets/breakeven_trail_copy.dart';
import '../widgets/connection_status_badge.dart';
import '../widgets/feature_info_icon.dart';
import '../widgets/managed_terminals_section.dart';
import '../widgets/market_sessions_card.dart';
import '../../../core/utils/price_format.dart';
import '../../plan/widgets/plan_status_strip.dart';
import '../../zones/widgets/trade_zone_strip.dart';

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
///
/// Every section is a block (dashboard_blocks.dart): the trader can reorder,
/// resize, hide and re-add them from the AppBar's Customize button. Out of
/// the box only the essentials show -- connection, accounts, equity, risk,
/// what is open, and automation.
class DashboardTab extends ConsumerWidget {
  const DashboardTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accountCount = ref.watch(dashboardProvider.select((s) => s.accounts.length));
    final showAlerts = ref.watch(featureFlagsProvider.select((f) => f.showAlerts));
    final showMarketSessions = ref.watch(featureFlagsProvider.select((f) => f.showMarketSessions));
    final layout = ref.watch(blockLayoutProvider(kDashboardScreen));
    final experimental = ref.watch(featureFlagsProvider.select((f) => f.useExperimentalDesign));

    // Nothing connected yet: say so once, in place of every block that would
    // otherwise be a screen of dashes -- whatever the layout.
    if (accountCount == 0) {
      return SafeArea(
        child: _PullToRefresh(
          child: RememberedScroll(
            id: 'dashboard-waiting',
            builder: (context, controller) => ListView(
              controller: controller,
              physics: const AlwaysScrollableScrollPhysics(),
              padding: AppSpacing.pagePadding,
              children: const [
                _ConnectionHeader(),
                AppSpacing.gapLg,
                _WaitingCard(),
                // The one way to get a first account without RDP-ing into
                // the VPS -- renders nothing unless the bridge can provision.
                AppSpacing.gapLg,
                ManagedTerminalsSection(),
              ],
            ),
          ),
        ),
      );
    }

    final builders = <String, BlockBuilder>{
      DashboardBlocks.connection: (_, size) => const BlockContent.box(_ConnectionHeader()),
      // One account needs no list -- the hero already states its equity and
      // the AppBar chip names it. The list earns its space only when there
      // is a comparison to make.
      DashboardBlocks.accounts: (_, size) =>
          accountCount >= 2 ? BlockContent.box(_AccountsBlock(size: size)) : null,
      DashboardBlocks.equity: (_, size) => BlockContent.box(_EquityHero(size: size)),
      DashboardBlocks.risk: (_, size) => BlockContent.box(_RiskCard(size: size)),
      DashboardBlocks.nudge: (_, size) => showAlerts ? const BlockContent.box(_SmartNudge()) : null,
      DashboardBlocks.workingSet: (_, size) => BlockContent.box(_WorkingSetCard(size: size)),
      DashboardBlocks.exposure: (_, size) => const BlockContent.box(_ExposureCard()),
      // Market context rather than account state.
      DashboardBlocks.sessions: (_, size) => showMarketSessions ? const BlockContent.box(MarketSessionsCard()) : null,
      DashboardBlocks.liveMonitor: (_, size) => const BlockContent.box(LiveMonitorCard()),
      DashboardBlocks.quickTrade: (_, size) => const BlockContent.box(QuickTradeCard()),
      DashboardBlocks.bankPartial: (_, size) => const BlockContent.box(BankPartialCard()),
      DashboardBlocks.automation: (_, size) => const BlockContent.box(_AutomationCard()),
    };

    // Settings > Appearance > "New look" (on by default): swap just the three
    // headline blocks. Everything else -- Automation (Breakeven, Trail, Manual
    // TP Guard, Auto-Strategy), Quick trade, Bank partial -- and the pinned
    // Strategy deploys stay, so the design never hides a control.
    var effectiveLayout = layout;
    if (experimental) {
      builders[DashboardBlocks.equity] = (_, __) => const BlockContent.box(ExpHero());
      builders[DashboardBlocks.risk] = (_, __) => const BlockContent.box(ExpRiskMeter());
      builders[DashboardBlocks.workingSet] = (_, __) => const BlockContent.box(ExpPositions());
      // The new risk and positions cards are full-width: a half-width tile
      // is too narrow for their rows.
      const fullWidth = {DashboardBlocks.risk, DashboardBlocks.workingSet};
      effectiveLayout = BlockLayout([
        for (final e in layout.entries)
          fullWidth.contains(e.id) && e.size == BlockSize.small ? e.copyWith(size: BlockSize.medium) : e,
      ]);
    }

    return SafeArea(
      child: _PullToRefresh(
        // Resumes at the same scroll offset after a hop to another tab.
        child: RememberedScroll(
          id: 'dashboard',
          builder: (context, controller) => CustomScrollView(
            controller: controller,
            // A short Dashboard must still be pullable.
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              // Running Strategy N/S deploys, pinned above the customizable
              // blocks so their Stop buttons can never be hidden (see
              // StrategyDeploysCard). Renders nothing when nothing is deployed.
              const SliverPadding(
                padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
                sliver: SliverToBoxAdapter(child: StrategyDeploysCard()),
              ),
              ...buildBlockSlivers(context: context, layout: effectiveLayout, builders: builders),
            ],
          ),
        ),
      ),
    );
  }
}

/// Pull down to nudge the link. Everything on this screen is pushed by the
/// bridge as it changes, so there is nothing to re-download; what a pull can
/// usefully do depends on the link:
///
/// - no live connection: retry it now ([DashboardNotifier.reconnectNow]);
/// - connected but the bridge has gone quiet ([DashboardState.telemetryStale]):
///   force a fresh socket ([DashboardNotifier.reconnectAfterResume]);
/// - healthy: re-ask for the drawdown reading the risk card shows
///   ([DashboardNotifier.refreshRiskReading]).
///
/// The indicator settles after a short beat rather than waiting on an answer
/// that may never come; the connection pill and banner say what happened.
class _PullToRefresh extends ConsumerWidget {
  const _PullToRefresh({required this.child});

  static const _settleAfter = Duration(milliseconds: 700);

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tokens;
    return RefreshIndicator(
      color: tokens.brand,
      backgroundColor: tokens.surfaceRaised,
      onRefresh: () async {
        AppHaptics.selection();
        final state = ref.read(dashboardProvider);
        final notifier = ref.read(dashboardProvider.notifier);
        if (state.connectionStatus != WebSocketConnectionStatus.connected) {
          notifier.reconnectNow();
        } else if (state.telemetryStale) {
          notifier.reconnectAfterResume();
        } else {
          notifier.refreshRiskReading();
        }
        await Future<void>.delayed(_settleAfter);
      },
      child: child,
    );
  }
}

/// The accounts list as a Dashboard block, titled like the other cards.
class _AccountsBlock extends StatelessWidget {
  const _AccountsBlock({required this.size});

  final BlockSize size;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: AppSpacing.xs, bottom: AppSpacing.sm),
          child: Text('ACCOUNTS', style: context.sectionLabel),
        ),
        AccountList(size: size),
        // The selected account's trading plan: room left today, or the lock.
        const PlanStatusStrip(margin: EdgeInsets.only(top: AppSpacing.sm)),
        // A zone that is close to price or filled, as one quiet line. Renders
        // nothing otherwise, and changes no control on this screen.
        const TradeZoneStrip(margin: EdgeInsets.only(top: AppSpacing.xs)),
        AppSpacing.gapMd,
        const ManagedTerminalsSection(),
      ],
    );
  }
}

/// Kept as a named widget so the string stays in one place -- `widget_test`
/// anchors the disconnected dashboard on it.
const _waitingForAccount = Text('Waiting for a connected account...');

class _WaitingCard extends ConsumerWidget {
  const _WaitingCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(dashboardProvider.select((s) => s.connectionStatus));
    return AppCard(child: FirstRunChecklist(status: status, waiting: _waitingForAccount));
  }
}

/// Connection health, and latency when the trader has asked to see it.
class _ConnectionHeader extends ConsumerWidget {
  const _ConnectionHeader();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (status, error, latency) = ref.watch(
      dashboardProvider.select((s) => (s.connectionStatus, s.lastConnectionError, s.latencyMs)),
    );
    final showLatency = ref.watch(featureFlagsProvider.select((f) => f.showNetworkLatency));

    // Wraps rather than overflowing: on a phone the badge (with its
    // Reconnect button while disconnected) plus the latency figure can be
    // wider than the screen.
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.xs,
      children: [
        ConnectionStatusBadge(
          status: status,
          lastError: error,
          onReconnect: ref.read(dashboardProvider.notifier).reconnectNow,
        ),
        const CommandQueueIndicator(),
        if (showLatency)
          Text(
            latency == null ? 'Latency: -- ms' : 'Latency: $latency ms',
            style: context.text.labelMedium?.copyWith(fontFeatures: AppTypography.numericFeatures),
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
  const _EquityHero({this.size = BlockSize.large});

  /// Small: equity and floating only. Medium adds balance and realized.
  /// Large adds the session curve.
  final BlockSize size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (equity, balance, currency) = ref.watch(
      dashboardProvider.select((s) => (s.equity, s.balance, s.currency)),
    );
    final floating = ref.watch(dashboardProvider.select((s) => s.basketStatus?.accountFloatingPnl));
    // Switching account swaps the figure rather than moving it.
    final accountId = ref.watch(dashboardProvider.select((s) => s.selectedAccountId));
    final history = ref.watch(dashboardProvider.select((s) => s.equityHistory));
    final stats = SessionTradeStats.from(ref.watch(dashboardProvider.select((s) => s.recentTradeUpdates)));

    final small = size == BlockSize.small;
    return _HeroSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('EQUITY', style: context.sectionLabel),
          const SizedBox(height: 2),
          // Animated so a ticking equity eases rather than flickers. Laid
          // out from the start edge: the default centred stack made the
          // outgoing and incoming figures hop sideways whenever the number
          // of digits changed.
          AnimatedSwitcher(
            duration: AppMotion.toggle,
            layoutBuilder: (current, previous) => Stack(
              alignment: AlignmentDirectional.centerStart,
              children: [...previous, ?current],
            ),
            child: SplitFigure(
              equity == null ? '--' : formatMoney(equity, currency),
              key: ValueKey(equity),
              style: (small ? context.text.titleLarge : context.text.displaySmall)
                  ?.copyWith(fontFeatures: AppTypography.numericFeatures),
            ),
          ),
          if (floating != null) ...[
            const SizedBox(height: 2),
            Row(
              children: [
                LiveFlash(
                  value: floating,
                  identity: accountId,
                  child: PnlText(
                    floating,
                    currency: currency,
                    style: context.text.titleSmall?.copyWith(fontFeatures: AppTypography.numericFeatures),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Flexible(child: Text(small ? 'floating' : 'floating · all legs', style: context.text.labelMedium)),
              ],
            ),
          ],
          if (!small) ...[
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
          ],
          if (size == BlockSize.large && history.values.length >= 2) ...[
            AppSpacing.gapMd,
            GradientLineChart(
              drawInKey: 'dashboard-equity',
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

/// The hero's card: a plain [AppCard] in the classic design, or the design's
/// own gradient when it has one ([AppTokens.heroGradient]).
class _HeroSurface extends StatelessWidget {
  const _HeroSurface({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final gradient = tokens.heroGradient;
    if (gradient == null) return AppCard(child: child);
    return Container(
      padding: AppSpacing.cardPadding,
      decoration: BoxDecoration(
        gradient: gradient,
        borderRadius: context.shape.heroRadius,
        border: Border.all(color: tokens.strokeOf(tokens.brand)),
        boxShadow: tokens.cardShadow,
      ),
      child: child,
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
  const _RiskCard({this.size = BlockSize.medium});

  /// Small: the ring and drawdown used, as a half-width tile. Medium adds
  /// equity/balance beside the ring.
  final BlockSize size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tokens;
    final risk = ref.watch(dashboardProvider.select((s) => s.strategyRecommendation?.risk));
    final ratio = ref.watch(dashboardProvider.select((s) => s.equityToBalancePercent));

    final currency = ref.watch(dashboardProvider.select((s) => s.currency));
    final ksStatus = ref.watch(dashboardProvider.select((s) => s.basketStatus?.killSwitch));
    // The EA's live kill-switch is what actually trips, so when it is reported
    // and armed it is the ring's source; the bridge's risk read below remains
    // the fallback for an older EA (no `killSwitch`) or a disabled guard.
    final ks = ksStatus != null && ksStatus.isActive ? ksStatus : null;

    final max = ks != null
        ? ks.maxDrawdownPercent
        : (risk != null && risk.ceilingKnown ? risk.maxAccountDrawdownPercent : null);
    final used = ks != null ? ks.drawdownPercent : risk?.usedDrawdownPercent;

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

    if (size == BlockSize.small) {
      return AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: RingProgressChart(
                size: 96,
                semanticsLabel: _drawdownSemantics(known: known, used: used ?? 0, max: max ?? 0),
                stroke: 8,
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
                      style: context.text.titleMedium?.copyWith(fontFeatures: AppTypography.numericFeatures),
                    ),
                    Text('headroom', style: context.text.labelSmall),
                  ],
                ),
              ),
            ),
            AppSpacing.gapSm,
            _RiskLegend(
              label: 'DRAWDOWN USED',
              value: known ? '${used.toStringAsFixed(1)}% of ${max.toStringAsFixed(0)}%' : '--',
              color: drawdownColor,
            ),
            if (ks != null) ...[
              AppSpacing.gapXs,
              _RiskLegend(
                label: 'KILL-SWITCH FLOOR',
                value: formatMoney(ks.equityFloor, currency),
                color: tokens.textSecondary,
              ),
            ],
            if (!known) ...[
              AppSpacing.gapXs,
              Text('Waiting on the bridge for this account\'s risk read.', style: context.text.labelSmall),
            ],
          ],
        ),
      );
    }

    return AppCard(
      child: Row(
        children: [
          RingProgressChart(
            size: 124,
            semanticsLabel: _drawdownSemantics(known: known, used: used ?? 0, max: max ?? 0),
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
                if (ks != null) ...[
                  AppSpacing.gapMd,
                  Row(
                    children: [
                      Expanded(
                        child: _RiskLegend(
                          label: 'KILL-SWITCH BASE',
                          value: formatMoney(ks.peakEquity, currency),
                          color: tokens.textSecondary,
                        ),
                      ),
                      Expanded(
                        child: _RiskLegend(
                          label: 'FLOOR',
                          value: formatMoney(ks.equityFloor, currency),
                          color: tokens.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ] else if (ksStatus != null && !ksStatus.enabled) ...[
                  AppSpacing.gapSm,
                  Text('EA kill-switch is off.', style: context.text.labelSmall),
                ],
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
  const _WorkingSetCard({this.size = BlockSize.medium});

  /// Small stacks the counts vertically for a half-width tile.
  final BlockSize size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final basket = ref.watch(dashboardProvider.select((s) => s.basketStatus));

    if (basket == null) {
      return AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('WORKING NOW', style: context.sectionLabel),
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
          Text('WORKING NOW', style: context.sectionLabel),
          AppSpacing.gapSm,
          if (managed == 0 && unmanaged == 0 && pending == 0)
            Text('Nothing open and nothing resting.', style: context.text.bodySmall)
          else if (size == BlockSize.small)
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _CountFigure(label: 'EA POSITIONS', value: '$managed'),
                if (unmanaged > 0) ...[
                  AppSpacing.gapSm,
                  _CountFigure(label: 'HAND-OPENED', value: basket.unmanagedTruncated ? '$unmanaged+' : '$unmanaged'),
                ],
                AppSpacing.gapSm,
                _CountFigure(label: 'PENDING', value: basket.pendingTruncated ? '$pending+' : '$pending'),
              ],
            )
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
              Text('EXPOSURE BY SYMBOL', style: context.sectionLabel),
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
    final max = risk != null && risk.ceilingKnown ? risk.maxAccountDrawdownPercent : null;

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
        borderRadius: context.shape.cardRadius,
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
    final breakevenTrailCoverage = ref.watch(dashboardProvider.select((s) => s.globalBreakevenTrailCoverage));
    final breakevenTrailDistancePips =
        ref.watch(dashboardProvider.select((s) => s.globalBreakevenTrailDistancePips));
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

    // The trail row's detail line, one clause per setting so it only names
    // what is actually in force -- a distance of 0 and "All legs" are the
    // original trail and need no mention.
    final trailStepLine = breakevenTrailStepPips == null
        ? 'Keeps tightening each locked leg\'s stop as price runs further, in fixed pip steps.'
        : 'Moves a locked leg\'s stop again every ${_trailPips(breakevenTrailStepPips)} pips of further '
            'favorable movement.';
    final trailDistanceLine = breakevenTrailDistancePips != null && breakevenTrailDistancePips > 0
        ? ' Kept ${_trailPips(breakevenTrailDistancePips)} pips (plus fees) behind price.'
        : '';
    final trailCoverageLine = breakevenTrailCoverage == BreakevenTrailCoverage.half
        ? ' Only the oldest half of each pair\'s locked legs trail; the rest stay at breakeven.'
        : '';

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
            onEdit: () => showAutomationEditSheet(
              context,
              title: 'Global Basket Breakeven',
              child: const BasketScopeTuningSection(),
            ),
          ),
          const Divider(height: AppSpacing.xl),
          _AutomationRow(
            title: 'Trail Past Breakeven',
            info: const FeatureInfoIcon(
              title: 'Trail Past Breakeven',
              explanation: kBreakevenTrailExplanation,
              example: kBreakevenTrailExample,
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
                : '$trailStepLine$trailDistanceLine$trailCoverageLine Step and distance: tap Edit.',
            enabled: breakevenTrailEnabled,
            onChanged: connected && breakevenEnabled ? notifier.setGlobalBreakevenTrail : null,
            onEdit: () => showAutomationEditSheet(
              context,
              title: 'Trail Past Breakeven',
              child: const BreakevenTrailSection(),
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          // All/Half coverage. Only operable while the trail itself is
          // armed: changing it re-sends the trail's current `enabled`, and a
          // selector that silently did nothing while the trail is off would
          // read as broken.
          Align(
            alignment: Alignment.centerLeft,
            child: SegmentedButton<BreakevenTrailCoverage>(
              key: const Key('breakevenTrailCoverage'),
              segments: const [
                ButtonSegment(value: BreakevenTrailCoverage.all, label: Text('All legs')),
                ButtonSegment(value: BreakevenTrailCoverage.half, label: Text('Half')),
              ],
              selected: {breakevenTrailCoverage},
              onSelectionChanged: connected && breakevenEnabled && breakevenTrailEnabled
                  ? (s) => notifier.setGlobalBreakevenTrailCoverage(s.first)
                  : null,
            ),
          ),
          const Divider(height: AppSpacing.xl),
          const _ManualTpGuardRow(),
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
            // Nothing to tune: the row is a gate over grid and VWAP Fade
            // deploys, whose parameters live on the Execution tab.
            editLabel: 'Info',
            onEdit: () => showAutomationEditSheet(
              context,
              title: 'Auto-Strategy',
              child: Text(
                '$_autoStrategyExplanation\n\nAuto-Strategy has no settings of its own. Grid and VWAP Fade '
                'parameters are set on the Execution tab.',
                style: context.text.bodyMedium,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Manual TP Guard row: arm/disarm here, tune in the edit sheet (the same
/// [ManualTpGuardSection] Settings shows). Status is only ever what the EA
/// last reported: there is no optimistic flip, the switch follows the
/// EA_CONFIG echo.
class _ManualTpGuardRow extends ConsumerWidget {
  const _ManualTpGuardRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final connected = ref.watch(
      dashboardProvider.select((s) => s.connectionStatus == WebSocketConnectionStatus.connected),
    );
    final config = ref.watch(dashboardProvider.select((s) => s.eaConfig));
    final groups = ref.watch(dashboardProvider.select((s) => s.basketStatus?.manualTpGroups));
    final currency = ref.watch(dashboardProvider.select((s) => s.currency));
    final effective = config?.manualTpGuardEffective;
    final enabled = effective?.enabled ?? false;
    final settable = connected && config != null && config.isManualTpGuardSettable('enabled');

    final String status;
    final String detail;
    if (effective == null) {
      status = connected ? 'Waiting for EA' : 'Offline';
      detail = 'The EA reports this guard once it is connected. Needs EA 3.80 or later.';
    } else if (!enabled) {
      status = 'Off';
      detail = 'Positions you open by hand keep whatever TP you set.';
    } else {
      final set = groups?.where((g) => g.state == ManualTpGroupState.ok).length ?? 0;
      final total = groups?.length ?? 0;
      status = 'Armed';
      final target = effective.mode == ManualTpMode.money
          ? formatMoney(effective.money, currency)
          : '${_trailPips(effective.pips)} pips';
      detail = total == 0
          ? 'Sets a $target TP on hand-opened trades. No hand-opened trades right now.'
          : 'Sets a $target TP on hand-opened trades. TP set on $set of $total pair groups.';
    }

    return _AutomationRow(
      title: 'Manual TP Guard',
      info: const FeatureInfoIcon(
        title: 'Manual TP Guard',
        explanation: _manualTpGuardExplanation,
        example: _manualTpGuardExample,
      ),
      status: status,
      detail: detail,
      enabled: enabled,
      onChanged: settable ? (value) => _confirmAndSend(context, ref, value, effective, currency) : null,
      onEdit: () => showAutomationEditSheet(
        context,
        title: 'Manual TP Guard',
        child: const ManualTpGuardSection(),
      ),
    );
  }

  Future<void> _confirmAndSend(
    BuildContext context,
    WidgetRef ref,
    bool turnOn,
    EaManualTpGuardConfigValues? effective,
    String? currency,
  ) async {
    if (effective == null) return;
    final target = effective.mode == ManualTpMode.money
        ? formatMoney(effective.money, currency)
        : '${_trailPips(effective.pips)} pips';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(turnOn ? 'Turn on the Manual TP Guard?' : 'Turn off the Manual TP Guard?'),
        content: Text(
          turnOn
              ? 'The EA will set a $target take profit on hand-opened positions that have none. '
                  'TPs you set yourself are kept. Change the distance with Edit.'
              : 'The EA stops setting take profits on hand-opened positions. TPs it already set stay on the trades.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(
            key: const Key('manualTpGuardConfirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(turnOn ? 'Turn on' : 'Turn off'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    // Only `enabled` changes: the mode and values the EA runs stay as they are.
    ref.read(dashboardProvider.notifier).setEaConfig(
          SetEaConfigPayload.manualTpGuard(
            requestId: 'mtg-${DateTime.now().microsecondsSinceEpoch}',
            enabled: turnOn,
          ),
        );
  }
}

const _manualTpGuardExplanation =
    'Automatically sets a take profit on positions you open by hand, at a fixed pip distance or a money '
    'target per pair and direction. A TP you set yourself is never changed. The EA does the work, so '
    'this only takes effect while it is connected.';
const _manualTpGuardExample =
    'Guard on at 20 pips: you buy EURUSD by hand with no TP, and the EA sets the TP 20 pips above your average entry.';

/// One switch row: name, state pill, one line of what it currently means.
class _AutomationRow extends StatelessWidget {
  const _AutomationRow({
    required this.title,
    required this.info,
    required this.status,
    required this.detail,
    required this.enabled,
    required this.onChanged,
    this.onEdit,
    this.editLabel = 'Edit',
  });

  /// Opens this feature's settings in place. Null for a row with none.
  final VoidCallback? onEdit;
  final String editLabel;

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
              // Wraps on a narrow phone rather than pushing the pill off
              // the edge.
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: AppSpacing.xs,
                children: [
                  Text(title, style: context.text.titleSmall),
                  info,
                  StatusPill(label: status, accent: enabled ? tokens.positive : tokens.textSecondary),
                ],
              ),
              AppSpacing.gapXs,
              Text(detail, style: context.text.bodySmall),
              if (onEdit != null)
                TextButton(
                  key: Key('automationEdit-$title'),
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(48, 36),
                    alignment: Alignment.centerLeft,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: onEdit,
                  child: Text(editLabel),
                ),
            ],
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Switch(value: enabled, onChanged: onChanged),
      ],
    );
  }
}

/// A whole pip count without a trailing ".0", otherwise one decimal.
String _trailPips(double pips) => trimDecimals(pips, 2);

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

// Trail Past Breakeven's explainer is shared with its Settings card -- see
// breakeven_trail_copy.dart.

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
    'its fade entry.\n\n'
    'Switching this off also cancels any in-flight staggered execution queue (a '
    'market-order grid leg being filled in smaller slices), '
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

/// Screen-reader text for the drawdown ring. Unknown is not zero: the ring
/// is drawn with placeholder 0 / 100 values when no reading has arrived, and
/// the generated label used to announce exactly those.
String _drawdownSemantics({required bool known, required double used, required double max}) => known
    ? 'Drawdown used ${used.toStringAsFixed(1)} percent of a ${max.toStringAsFixed(1)} percent limit, '
        '${(max - used).toStringAsFixed(1)} percent headroom'
    : 'Drawdown used: not reported yet';
