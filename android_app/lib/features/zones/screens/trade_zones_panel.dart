import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/trade_zones_status.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/theme_context.dart';
import '../../../widgets/notice_banner.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../state/trade_zones_provider.dart';
import '../widgets/trade_zone_card.dart';
import '../widgets/trade_zone_sheet.dart';

/// The Zones mode of the Execution tab: the account's zones as cards and a
/// New zone button. Until the EA has sent a TRADE_ZONES_STATUS the panel says
/// Zones are not available on this account and offers nothing to place, which
/// mirrors the bridge refusing new zones for an EA that predates them.
class TradeZonesPanel extends ConsumerWidget {
  const TradeZonesPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(selectedTradeZonesProvider);
    final accountId = ref.watch(dashboardProvider.select((s) => s.selectedAccountId));
    final currency = ref.watch(dashboardProvider.select((s) => s.currency));
    final notifier = ref.read(tradeZonesProvider.notifier);

    if (status == null) {
      return ListView(
        padding: const EdgeInsets.all(AppSpacing.lg),
        children: const [
          NoticeBanner(
            key: ValueKey('zones-unavailable'),
            headline: 'Zones are not available on this account yet',
            detail: "Waiting for the account's EA. If this stays, its EA needs updating to 4.46 or newer, then reconnect.",
            severity: NoticeSeverity.caution,
          ),
        ],
      );
    }

    // Live zones first, finished ones after, each group in the EA's order.
    final zones = [...status.zones.where((z) => !z.isFinished), ...status.zones.where((z) => z.isFinished)];

    bool report(bool sent) {
      if (!sent) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Not connected to the bridge')));
      }
      return sent;
    }

    return ListView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      children: [
        Text(
          'A zone places a ladder of limit orders inside a price band, all sharing your stop loss and take profit. Nothing is sent at market.',
          style: context.text.bodySmall?.copyWith(color: context.tokens.textSecondary),
        ),
        const SizedBox(height: AppSpacing.md),
        if (zones.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
            child: Text('No zones yet.', key: const ValueKey('zones-empty'), style: context.text.bodyMedium?.copyWith(color: context.tokens.textSecondary)),
          ),
        for (final zone in zones) ...[
          TradeZoneCard(
            zone: zone,
            currency: currency,
            onPause: () => report(notifier.pause(accountId, zone.zoneId)),
            onResume: () => report(notifier.resume(accountId, zone.zoneId)),
            onRemove: () => _confirmRemove(context, zone, () => accountId, notifier),
          ),
          const SizedBox(height: AppSpacing.md),
        ],
        FilledButton.icon(
          key: const ValueKey('zones-new'),
          onPressed: () => showTradeZoneSheet(context),
          icon: const Icon(Icons.add),
          label: const Text('New zone'),
        ),
      ],
    );
  }

  /// Remove cancels the zone's resting limits. Closing its open positions is a
  /// separate, off-by-default choice, so removing a zone never closes a trade
  /// the trader did not explicitly ask to close.
  Future<void> _confirmRemove(BuildContext context, TradeZoneStatus zone, String? Function() accountId, TradeZonesNotifier notifier) async {
    final hasOpen = zone.openVolume > 0;
    var closeToo = false;
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: Text('Remove ${zone.isBuy ? 'Buy' : 'Sell'} zone ${zone.symbol}?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Its resting limit orders are cancelled.'),
              if (hasOpen) ...[
                const SizedBox(height: AppSpacing.sm),
                const Text('Open positions keep their stop loss and take profit unless you also close them.'),
                CheckboxListTile(
                  key: const ValueKey('zone-remove-close'),
                  contentPadding: EdgeInsets.zero,
                  value: closeToo,
                  onChanged: (v) => setState(() => closeToo = v ?? false),
                  title: const Text('Also close open positions'),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Remove zone')),
          ],
        ),
      ),
    );
    if (result != true) return;
    final sent = notifier.remove(accountId(), zone.zoneId, closePositions: closeToo);
    if (!sent && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Not connected to the bridge')));
    }
  }
}
