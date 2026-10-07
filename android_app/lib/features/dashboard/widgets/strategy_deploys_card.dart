import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/strategy_deploys_status.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../widgets/app_card.dart';
import '../providers/dashboard_providers.dart';

/// Standing Strategy N (Night Scalp) / Strategy S (Swing) deploys on the
/// selected account, each with a Stop button.
///
/// Deliberately outside the Dashboard's customizable block layout and not
/// behind any feature flag: these deploys trade on their own and survive EA
/// restarts, so the way to stop one must never be hideable. Renders nothing
/// while no deploy is running.
class StrategyDeploysCard extends ConsumerWidget {
  const StrategyDeploysCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final deploys = ref.watch(dashboardProvider.select((s) => s.strategyDeploys));
    if (deploys.isEmpty) return const SizedBox.shrink();
    final connected =
        ref.watch(dashboardProvider.select((s) => s.connectionStatus)) == WebSocketConnectionStatus.connected;
    final theme = Theme.of(context);

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('STRATEGY DEPLOYS', style: theme.textTheme.labelSmall),
          AppSpacing.gapSm,
          for (final deploy in deploys)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('${deploy.strategy.label} · ${deploy.symbol}'),
              subtitle: Text(
                [
                  deploy.stateLabel,
                  '${deploy.tradesToday} trade(s) today',
                  if (deploy.lastReason != null) deploy.lastReason!,
                ].join(' · '),
              ),
              trailing: TextButton(
                onPressed: connected ? () => _confirmStop(context, ref, deploy) : null,
                child: const Text('Stop'),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _confirmStop(BuildContext context, WidgetRef ref, StrategyDeployStatus deploy) async {
    final closePositions = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => _StopDialog(deploy: deploy),
    );
    if (closePositions == null) return; // cancelled
    ref.read(dashboardProvider.notifier).stopStrategyDeploy(deploy.deployId, closePositions: closePositions);
  }
}

/// Pops `null` on cancel, otherwise whether to also close the open position.
/// Closing defaults OFF: stopping a strategy must never close a trade the
/// trader didn't explicitly ask to close.
class _StopDialog extends StatefulWidget {
  const _StopDialog({required this.deploy});

  final StrategyDeployStatus deploy;

  @override
  State<_StopDialog> createState() => _StopDialogState();
}

class _StopDialogState extends State<_StopDialog> {
  bool _closePositions = false;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Stop ${widget.deploy.strategy.label} on ${widget.deploy.symbol}?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('No new trades will be opened.'),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: _closePositions,
            onChanged: (v) => setState(() => _closePositions = v ?? false),
            title: const Text('Also close its open position'),
            subtitle: const Text('Otherwise it keeps its stop loss and take profit.'),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.of(context).pop(_closePositions), child: const Text('Stop')),
      ],
    );
  }
}
