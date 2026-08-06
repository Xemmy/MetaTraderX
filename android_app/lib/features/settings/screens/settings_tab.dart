import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/settings/feature_flags_providers.dart';
import '../../onboarding/screens/setup_screen.dart';

/// Settings tab (CLAUDE.md Phase 2): a clean, dark-mode configuration menu
/// bound to [featureFlagsProvider] -- the Dynamic Visibility Engine's
/// switches -- plus a shortcut into the bridge connection setup screen.
class SettingsTab extends ConsumerWidget {
  const SettingsTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final flags = ref.watch(featureFlagsProvider);
    final notifier = ref.read(featureFlagsProvider.notifier);

    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('Dashboard & Execution', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          _FlagTile(
            title: 'Price ↔ Points Calculator',
            subtitle: 'Show the bidirectional price/points calculator on the Execution tab.',
            value: flags.showPricePointsCalc,
            onChanged: notifier.setShowPricePointsCalc,
          ),
          _FlagTile(
            title: 'Strategy X Grid Mode',
            subtitle: 'Show the Manual Order / Strategy X Grid toggle and grid deploy form.',
            value: flags.showStrategyXMode,
            onChanged: notifier.setShowStrategyXMode,
          ),
          _FlagTile(
            title: 'Scalping Mode (Strategy Z VWAP)',
            subtitle: 'Show the Scalping tab and its XAUUSD VWAP-fade deploy form.',
            value: flags.showStrategyZVwapMode,
            onChanged: notifier.setShowStrategyZVwapMode,
          ),
          _FlagTile(
            title: 'Detailed Tranche Preview',
            subtitle: 'Show the per-tranche (A/B/C) lot breakdown in order summaries.',
            value: flags.showDetailedTranchePreview,
            onChanged: notifier.setShowDetailedTranchePreview,
          ),
          _FlagTile(
            title: 'Emergency / Nuke Buttons',
            subtitle: 'Show Close All / Nuke All / Scale Out and basket rules on the Dashboard tab.',
            value: flags.showEmergencyNukeButtons,
            onChanged: notifier.setShowEmergencyNukeButtons,
          ),
          _FlagTile(
            title: 'Network Latency',
            subtitle: 'Show live latency (ms) next to the VPS connection status and in Activity stats.',
            value: flags.showNetworkLatency,
            onChanged: notifier.setShowNetworkLatency,
          ),
          _FlagTile(
            title: 'Structure Map',
            subtitle: 'Show the multi-timeframe structure and points-of-interest map on the Activity tab.',
            value: flags.showStructureMap,
            onChanged: notifier.setShowStructureMap,
          ),
          _FlagTile(
            title: 'Pips Fields',
            subtitle: 'Show pips inputs alongside exact price for SL/TP. Off leaves exact price only, '
                'with quick-fill chips for the common distances.',
            value: flags.showPipsFields,
            onChanged: notifier.setShowPipsFields,
          ),
          _FlagTile(
            title: 'Rescue Hedge',
            subtitle: 'Offer a hedge on hand-opened losing positions. A hedge does not reduce a loss '
                '-- it freezes it, and costs spread, commission and swap to do so. Off by default.',
            value: flags.showRescueHedge,
            onChanged: notifier.setShowRescueHedge,
          ),
          const Divider(height: 32),
          Text('Multi-Account', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          _FlagTile(
            title: 'Trade Copier Broadcast',
            subtitle: 'Allow orders/grid deploys to broadcast to every connected MT5 account at once.',
            value: flags.enableTradeCopierBroadcast,
            onChanged: notifier.setEnableTradeCopierBroadcast,
          ),
          const Divider(height: 32),
          Text('Connection', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.dns_outlined),
            title: const Text('Bridge connection'),
            subtitle: const Text('WSS URL, HMAC secret, background keep-alive.'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const SetupScreen(isReconfigure: true)),
            ),
          ),
        ],
      ),
    );
  }
}

class _FlagTile extends StatelessWidget {
  const _FlagTile({required this.title, required this.subtitle, required this.value, required this.onChanged});

  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: theme.textTheme.bodyLarge),
                Text(subtitle, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline)),
              ],
            ),
          ),
          const SizedBox(width: 12),
          CupertinoSwitch(value: value, onChanged: onChanged),
        ],
      ),
    );
  }
}
