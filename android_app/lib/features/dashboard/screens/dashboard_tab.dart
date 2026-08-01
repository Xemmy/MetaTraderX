import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/account_snapshot.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/settings/feature_flags_providers.dart';
import '../providers/dashboard_providers.dart';
import '../widgets/broker_profile_badge.dart';
import '../widgets/connection_status_badge.dart';
import '../widgets/feature_info_icon.dart';
import '../widgets/live_metrics_panel.dart';

/// Dashboard tab (CLAUDE.md Phase 1 + multi-account "Account Hub"): an
/// Account Hub grid across the top -- one card per connected MT5 terminal
/// with its Balance/Equity/Margin Level, tap to make it the active account
/// app-wide -- followed by the selected account's live metrics and
/// per-account settings (Account Profile, Global Basket Breakeven,
/// Auto-Strategy -- the single master switch for the EA's autonomous
/// dormant-grid/VWAP/staggered-fill logic; strategy selection itself
/// always happens on the Execution tab, independent of this switch).
/// Emergency Actions & Basket Control lives on the Positions tab instead,
/// next to the positions it acts on.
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
          Text('Accounts', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          _AccountHub(
            accounts: state.sortedAccountEntries,
            selectedAccountId: state.selectedAccountId,
            onSelected: notifier.selectAccount,
          ),
          const SizedBox(height: 24),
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
          const SizedBox(height: 16),
          _SectionCard(
            title: 'Auto-Strategy',
            titleInfo: const FeatureInfoIcon(
              title: 'Auto-Strategy',
              explanation:
                  'This is the ONE Auto-Strategy control -- a single account-wide master switch '
                  'on the EA, not a strategy picker. You still choose Market Order, Strategy X '
                  'Grid, or Strategy Z VWAP yourself on the Execution tab, exactly as before, '
                  'whether this is on or off.\n\n'
                  'What it actually arms: three pieces of autonomous entry logic that only fire '
                  'while this switch is on --\n'
                  '1. Distance-Aware Grid Deployment Guard: activates a Strategy X Grid that came '
                  'back Dormant/Pending once price reaches its range and the trend clears.\n'
                  '2. Strategy Z VWAP\'s standing entry signal: keeps watching every closed '
                  'candle for its fade entry.\n'
                  '3. Staggered/TWAP Execution Engine: slices a market-order grid leg into '
                  'smaller fills over time instead of one shot.\n\n'
                  'Manually submitted orders and deploys (anything that fills immediately) are '
                  'unaffected either way. Switching this off immediately cancels any in-flight '
                  'staggered execution queue, but never touches positions already open.\n\n'
                  'How to use it: deploy your strategy from the Execution tab first, then come '
                  'back here and turn this on if you want its dormant/standing behavior to run '
                  'unattended. Leave it off if you\'d rather every entry happen only when you '
                  'explicitly submit it.',
              example:
                  'Example 1 -- Grid: you deploy a Strategy X Grid while the market is trending, '
                  'so it comes back Dormant/Pending. With Auto-Strategy ON, the EA activates it '
                  'on its own the moment price reaches your range and ADX drops back below '
                  'threshold. With it OFF, that grid just sits dormant forever, no matter what '
                  'price does, until you turn the switch on.\n\n'
                  'Example 2 -- VWAP: you deploy Strategy Z VWAP (a standing watcher, not a '
                  'one-shot order). With Auto-Strategy OFF, the EA holds the deploy but never '
                  'evaluates its entry signal. Turn it ON and the EA starts checking every '
                  'closed candle for the fade condition.\n\n'
                  'Example 3 -- Market order: you place a plain Market Order on the Execution '
                  'tab. It fills immediately either way -- this switch has no effect on it.',
            ),
            child: _AutoStrategySection(
              enabled: state.autoStrategyActive,
              onChanged: state.connectionStatus == WebSocketConnectionStatus.connected ? notifier.setAutoStrategy : null,
            ),
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}

/// Scrollable row of per-account cards -- Balance/Equity/Margin Level at a
/// glance, tap one to make it the active account for every other tab
/// (Execution/Positions/Activity all read the same [selectedAccountId]).
class _AccountHub extends StatelessWidget {
  const _AccountHub({required this.accounts, required this.selectedAccountId, required this.onSelected});

  final List<MapEntry<String, AccountSnapshot>> accounts;
  final String? selectedAccountId;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    if (accounts.isEmpty) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            'Waiting for a connected account...',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Theme.of(context).colorScheme.outline),
          ),
        ),
      );
    }

    return SizedBox(
      height: 108,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: accounts.length,
        separatorBuilder: (_, __) => const SizedBox(width: 10),
        itemBuilder: (context, index) {
          final entry = accounts[index];
          return _AccountCard(
            accountId: entry.key,
            snapshot: entry.value,
            selected: entry.key == selectedAccountId,
            onTap: () => onSelected(entry.key),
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
    final theme = Theme.of(context);
    final margin = snapshot.marginLevelEstimate;

    return SizedBox(
      width: 168,
      child: Card(
        color: selected ? theme.colorScheme.primaryContainer : null,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: selected ? BorderSide(color: theme.colorScheme.primary, width: 1.5) : BorderSide.none,
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  snapshot.displayLabel(accountId),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelLarge,
                ),
                _AccountCardRow(label: 'Bal', value: snapshot.balance?.toStringAsFixed(2) ?? '--'),
                _AccountCardRow(label: 'Eq', value: snapshot.equity?.toStringAsFixed(2) ?? '--'),
                _AccountCardRow(label: 'Mgn', value: margin == null ? '--' : '${margin.toStringAsFixed(0)}%'),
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
    final theme = Theme.of(context);
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(label, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline)),
        Text(value, style: theme.textTheme.bodySmall),
      ],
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

class _AutoStrategySection extends StatelessWidget {
  const _AutoStrategySection({required this.enabled, required this.onChanged});

  final bool enabled;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: const Text('Enable autonomous entry logic'),
      subtitle: Text(
        enabled
            ? 'Armed -- dormant grid activation, Strategy Z VWAP watching, and staggered fills are live'
            : 'Off -- dormant grids and standing VWAP deploys stay paused; manual orders are unaffected',
      ),
      value: enabled,
      onChanged: onChanged,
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
