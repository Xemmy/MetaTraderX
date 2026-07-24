import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/connection_status.dart';
import '../../../core/settings/feature_flags_providers.dart';
import '../providers/dashboard_providers.dart';
import '../widgets/broker_profile_badge.dart';
import '../widgets/connection_status_badge.dart';
import '../widgets/emergency_actions_panel.dart';
import '../widgets/feature_info_icon.dart';
import '../widgets/live_metrics_panel.dart';
import '../widgets/mode_toggle.dart';

/// Dashboard tab (CLAUDE.md Phase 1): high-level account metrics, live VPS
/// connection status + latency, and the global emergency/basket actions.
/// Reads the currently selected account's data via [dashboardProvider] --
/// switching accounts in the AppBar selector (see MainScreen) rebuilds
/// this tab against the new account automatically.
class DashboardTab extends ConsumerWidget {
  const DashboardTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(dashboardProvider);
    final notifier = ref.read(dashboardProvider.notifier);
    final flags = ref.watch(featureFlagsProvider);

    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              ConnectionStatusBadge(status: state.connectionStatus, lastError: state.lastConnectionError),
              if (flags.showNetworkLatency)
                Text(
                  state.latencyMs == null ? 'Latency: -- ms' : 'Latency: ${state.latencyMs} ms',
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(color: Theme.of(context).colorScheme.outline),
                ),
            ],
          ),
          const SizedBox(height: 16),
          LiveMetricsPanel(
            balance: state.balance,
            equity: state.equity,
            spread: state.spread,
            currency: state.currency,
          ),
          const SizedBox(height: 12),
          _MarginLevelTile(marginLevel: state.marginLevelEstimate),
          const SizedBox(height: 24),
          _SectionCard(
            title: 'Mode',
            child: ModeToggle(mode: state.mode, onChanged: notifier.setMode),
          ),
          const SizedBox(height: 16),
          _SectionCard(
            title: 'Account Profile',
            child: BrokerProfileBadge(detected: state.detectedBrokerProfile, rawLabel: state.brokerCompanyRaw),
          ),
          const SizedBox(height: 16),
          _SectionCard(
            title: 'Global Basket Breakeven',
            titleInfo: const FeatureInfoIcon(
              title: 'Global Basket Breakeven',
              explanation:
                  'Tracks total floating profit (P&L + swap + accrued commission) across every '
                  'position this EA owns, spanning every group and tranche. Once total profit '
                  'crosses your threshold, every currently-winning leg\'s stop loss moves to its '
                  'own fee-inclusive breakeven (entry + spread + commission + swap + a small '
                  'buffer). Legs still underwater are left alone -- they\'re what the basket\'s '
                  'aggregate profit is currently carrying. The lock re-arms once profit gives '
                  'back more than half the threshold.',
              example:
                  'Threshold \$50. Three legs open: +\$80, +\$20, -\$15 (total +\$85, armed). '
                  'The two winning legs get their SL moved to breakeven; the -\$15 leg is left '
                  'alone. If total profit later drops below \$25 (half of \$50), the lock re-arms '
                  'and can trigger again on the next crossing.',
            ),
            child: _GlobalBreakevenSection(
              enabled: state.globalBreakevenEnabled,
              locked: state.basketStatus?.breakevenLocked ?? false,
              totalFloatingPnl: state.basketStatus?.totalFloatingPnl,
              onChanged: state.connectionStatus == WebSocketConnectionStatus.connected ? notifier.setGlobalBreakeven : null,
            ),
          ),
          if (flags.showEmergencyNukeButtons) ...[
            const SizedBox(height: 16),
            _SectionCard(
              title: 'Emergency Actions & Basket Control',
              child: EmergencyActionsPanel(
                connected: state.connectionStatus == WebSocketConnectionStatus.connected,
                basketTargetEnabled: state.basketTargetEnabled,
                basketTargetMoney: state.basketTargetMoney,
                basketEquityTrailEnabled: state.basketEquityTrailEnabled,
                basketEquityTrailMoney: state.basketEquityTrailMoney,
                timeExitEnabled: state.timeExitEnabled,
                timeExitMaxMinutes: state.timeExitMaxMinutes,
                onCancelPendings: notifier.cancelPendings,
                onCloseAll: notifier.closeAllPositions,
                onNukeAll: notifier.nukeAll,
                onScaleOut: notifier.scaleOut,
                onSetBasketTarget: (enabled, targetMoney) => notifier.setBasketTarget(enabled: enabled, targetMoney: targetMoney),
                onSetBasketEquityTrail: (enabled, trailMoney) =>
                    notifier.setBasketEquityTrail(enabled: enabled, trailMoney: trailMoney),
                onSetTimeExitRule: (enabled, maxMinutesOpen) =>
                    notifier.setTimeExitRule(enabled: enabled, maxMinutesOpen: maxMinutesOpen),
              ),
            ),
          ],
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}

class _MarginLevelTile extends StatelessWidget {
  const _MarginLevelTile({required this.marginLevel});

  final double? marginLevel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('Margin Level', style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.outline)),
            Text(marginLevel == null ? '--' : '${marginLevel!.toStringAsFixed(1)}%', style: theme.textTheme.titleMedium),
          ],
        ),
      ),
    );
  }
}

class _GlobalBreakevenSection extends StatelessWidget {
  const _GlobalBreakevenSection({
    required this.enabled,
    required this.locked,
    required this.totalFloatingPnl,
    required this.onChanged,
  });

  final bool enabled;
  final bool locked;
  final double? totalFloatingPnl;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Lock winning legs at basket breakeven'),
          subtitle: Text(enabled && locked ? 'Armed and locked' : (enabled ? 'Armed, watching threshold' : 'Off')),
          value: enabled,
          onChanged: onChanged,
        ),
        if (totalFloatingPnl != null)
          Text(
            'Total basket floating P/L: ${totalFloatingPnl!.toStringAsFixed(2)}',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
          ),
      ],
    );
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({required this.title, required this.child, this.titleInfo});

  final String title;
  final Widget child;
  final Widget? titleInfo;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(title, style: Theme.of(context).textTheme.titleMedium),
                if (titleInfo != null) titleInfo!,
              ],
            ),
            const SizedBox(height: 12),
            child,
          ],
        ),
      ),
    );
  }
}
