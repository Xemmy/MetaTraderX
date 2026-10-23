import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/network/connection_status.dart';
import '../../core/settings/feature_flags_providers.dart';
import '../../core/settings/watchlist_repository.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/design_providers.dart';
import '../../core/theme/theme_context.dart';
import '../../core/utils/format_money.dart';
import '../../core/utils/session_trade_stats.dart';
import '../../features/dashboard/providers/dashboard_providers.dart';
import 'exp_widgets.dart';

/// Which screen an [ExpTabHeader] opens.
enum ExpTab { positions, execution, analytics, market, assistant, settings }

/// The experimental design's header for each screen: a hero card with the
/// screen's name and the few live figures that matter there. Renders nothing
/// (not even a gap) while the flag is off, so a tab can drop it in
/// unconditionally.
///
/// Presentation only: every figure is a read of existing state, and a figure
/// the bridge has not reported is `--`, never a zero.
class ExpTabHeader extends ConsumerWidget {
  const ExpTabHeader(this.tab, {super.key, this.padding = const EdgeInsets.only(bottom: AppSpacing.md)});

  final ExpTab tab;

  /// Space around the header, only present while the header is.
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final on = ref.watch(featureFlagsProvider.select((f) => f.useExperimentalDesign));
    if (!on) return const SizedBox.shrink();
    return Padding(
      padding: padding,
      child: switch (tab) {
        ExpTab.positions => const _PositionsHeader(),
        ExpTab.execution => const _ExecutionHeader(),
        ExpTab.analytics => const _AnalyticsHeader(),
        ExpTab.market => const _MarketHeader(),
        ExpTab.assistant => const _AssistantHeader(),
        ExpTab.settings => const _SettingsHeader(),
      },
    );
  }
}

class _PositionsHeader extends ConsumerWidget {
  const _PositionsHeader();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tokens;
    final currency = ref.watch(dashboardProvider.select((s) => s.currency));
    final basket = ref.watch(dashboardProvider.select((s) => s.basketStatus));
    final floating = basket?.accountFloatingPnl;
    return ExpScreenHeader(
      icon: Icons.list_alt_outlined,
      title: 'Positions',
      subtitle: 'Everything open, pending and hand-opened',
      stats: [
        ExpStat(
          'Floating',
          floating == null ? '--' : formatMoney(floating, currency),
          color: floating == null ? null : tokens.pnl(floating),
        ),
        ExpStat('Open', basket == null ? '--' : '${basket.positions.length}'),
        ExpStat('Pending', basket == null ? '--' : '${basket.pendingOrders.length}'),
      ],
    );
  }
}

class _ExecutionHeader extends ConsumerWidget {
  const _ExecutionHeader();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tokens;
    final (equity, currency) = ref.watch(dashboardProvider.select((s) => (s.equity, s.currency)));
    final floating = ref.watch(dashboardProvider.select((s) => s.basketStatus?.accountFloatingPnl));
    final ks = ref.watch(dashboardProvider.select((s) => s.basketStatus?.killSwitch));
    final known = ks != null && ks.isActive;
    return ExpScreenHeader(
      icon: Icons.bolt,
      title: 'Execution',
      subtitle: 'Place orders and deploy strategies',
      stats: [
        ExpStat('Equity', equity == null ? '--' : formatMoney(equity, currency)),
        ExpStat(
          'Floating',
          floating == null ? '--' : formatMoney(floating, currency),
          color: floating == null ? null : tokens.pnl(floating),
        ),
        ExpStat('Drawdown', known ? '${ks.drawdownPercent.toStringAsFixed(1)}%' : '--'),
      ],
    );
  }
}

class _AnalyticsHeader extends ConsumerWidget {
  const _AnalyticsHeader();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tokens;
    final currency = ref.watch(dashboardProvider.select((s) => s.currency));
    final stats = SessionTradeStats.from(ref.watch(dashboardProvider.select((s) => s.recentTradeUpdates)));
    final closed = stats.closedCount;
    return ExpScreenHeader(
      icon: Icons.insights_outlined,
      title: 'Analytics',
      subtitle: 'Watchlist, alerts, news and this session',
      stats: [
        // A session with nothing closed has no realized figure to state.
        ExpStat(
          'Realized',
          closed == 0 ? '--' : formatMoney(stats.realizedPnl, currency),
          color: closed == 0 ? null : tokens.pnl(stats.realizedPnl),
        ),
        ExpStat('Closed', '$closed'),
        ExpStat('Win rate', stats.winRatePercent == null ? '--' : '${stats.winRatePercent!.toStringAsFixed(0)}%'),
      ],
    );
  }
}

class _MarketHeader extends ConsumerWidget {
  const _MarketHeader();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pairs = ref.watch(watchlistProvider).length;
    return ExpScreenHeader(
      icon: Icons.public,
      title: 'Market',
      subtitle: 'Sessions, news, structure and charts',
      stats: [ExpStat('Pairs watched', '$pairs')],
    );
  }
}

class _AssistantHeader extends StatelessWidget {
  const _AssistantHeader();

  @override
  Widget build(BuildContext context) {
    return const ExpScreenHeader(
      icon: Icons.auto_awesome_outlined,
      title: 'Assistant',
      subtitle: 'Ask about your account in plain words',
    );
  }
}

class _SettingsHeader extends ConsumerWidget {
  const _SettingsHeader();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final design = ref.watch(designProvider);
    final status = ref.watch(dashboardProvider.select((s) => s.connectionStatus));
    final accounts = ref.watch(dashboardProvider.select((s) => s.accounts.length));
    final tokens = context.tokens;
    return ExpScreenHeader(
      icon: Icons.tune,
      title: 'Settings',
      subtitle: 'Features, guards, appearance and security',
      stats: [
        ExpStat(
          'Bridge',
          switch (status) {
            WebSocketConnectionStatus.connected => 'Connected',
            WebSocketConnectionStatus.connecting => 'Connecting',
            WebSocketConnectionStatus.reconnecting => 'Reconnecting',
            WebSocketConnectionStatus.disconnected => 'Offline',
          },
          color: status == WebSocketConnectionStatus.connected ? tokens.positive : tokens.negative,
        ),
        ExpStat('Accounts', '$accounts'),
        ExpStat('Design', design.label),
      ],
    );
  }
}
