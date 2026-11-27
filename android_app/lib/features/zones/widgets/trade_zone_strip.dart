import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/trade_zones_status.dart';
import '../../../core/settings/feature_flags_providers.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/theme_context.dart';
import '../../execution/screens/execution_tab.dart';
import '../../main/state/selected_tab_provider.dart';
import '../state/trade_zones_provider.dart';

/// The nearest zone worth a glance, as one quiet line under the plan strip on
/// the Dashboard: "BUY zone XAUUSD is close (18 pips away) · Review". Renders
/// nothing unless a zone is close to price or holding a fill, so the Dashboard
/// stays exactly as it was for everyone else. Tapping it opens Zones on the
/// Execution tab. It is informational only: no control on Home changes.
class TradeZoneStrip extends ConsumerWidget {
  const TradeZoneStrip({super.key, this.margin = EdgeInsets.zero});

  final EdgeInsetsGeometry margin;

  /// The zone to mention: a filled one first, then the closest to price.
  static TradeZoneStatus? pick(List<TradeZoneStatus> zones) {
    final live = zones.where((z) => z.isNearOrLive).toList();
    if (live.isEmpty) return null;
    live.sort((a, b) {
      final aActive = a.state == 'ACTIVE' ? 0 : 1;
      final bActive = b.state == 'ACTIVE' ? 0 : 1;
      if (aActive != bActive) return aActive.compareTo(bActive);
      return a.distancePips.compareTo(b.distancePips);
    });
    return live.first;
  }

  /// The sentence shown for [zone] among [liveCount] near-or-live zones.
  static String describe(TradeZoneStatus zone, int liveCount) {
    final side = zone.isBuy ? 'Buy' : 'Sell';
    final base = zone.state == 'ACTIVE'
        ? '$side zone ${zone.symbol} has filled ${zone.tranchesFilled} of ${zone.tranchesPlanned}'
        : '$side zone ${zone.symbol} is close (${zone.distancePips.toStringAsFixed(1)} pips away)';
    return liveCount > 1 ? '$base · +${liveCount - 1} more' : base;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final enabled = ref.watch(featureFlagsProvider.select((f) => f.showTradeZonesMode));
    final status = ref.watch(selectedTradeZonesProvider);
    if (!enabled || status == null) return const SizedBox.shrink();
    final zone = pick(status.zones);
    if (zone == null) return const SizedBox.shrink();
    final liveCount = status.zones.where((z) => z.isNearOrLive).length;
    final tokens = context.tokens;
    return Padding(
      padding: margin,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppSpacing.sm),
        onTap: () {
          ref.read(requestedDeployModeProvider.notifier).state = DeployMode.zones;
          ref.read(selectedTabProvider.notifier).state = kExecutionTabIndex;
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
          child: Row(
            children: [
              Icon(Icons.circle, size: 8, color: tokens.brand),
              const SizedBox(width: AppSpacing.sm),
              Expanded(child: Text(describe(zone, liveCount), style: context.text.bodySmall?.copyWith(color: tokens.textSecondary))),
              Text('Review', style: context.text.labelMedium?.copyWith(color: tokens.brand)),
              Icon(Icons.chevron_right, size: 16, color: tokens.brand),
            ],
          ),
        ),
      ),
    );
  }
}
