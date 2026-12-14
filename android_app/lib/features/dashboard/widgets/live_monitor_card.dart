import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/tranche_summary.dart';
import '../../../widgets/app_section_card.dart';
import '../../../widgets/pnl_text.dart';
import '../providers/dashboard_providers.dart';

/// Dashboard "Live monitor": read-only. Session VWAP against price for the
/// symbol the EA is attached to, and the open EA legs by tranche. It sends
/// nothing; deploying Grid or VWAP Fade stays on the Execution tab.
class LiveMonitorCard extends ConsumerWidget {
  const LiveMonitorCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final positions = ref.watch(dashboardProvider.select((s) => s.basketStatus?.positions));
    final structure = ref.watch(dashboardProvider.select((s) => s.mtfStructure));
    final currency = ref.watch(dashboardProvider.select((s) => s.currency));
    final symbol = structure?.symbol ?? '';
    final tick = symbol.isEmpty ? null : ref.watch(dashboardProvider.select((s) => s.tickForSymbol(symbol)));
    final vwap = structure?.vwap;
    final price = tick == null ? null : (tick.bid + tick.ask) / 2;
    final tranches = summarizeTranches(positions ?? const []);

    return AppSectionCard(
      title: 'Live monitor',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(symbol.isEmpty ? 'No symbol yet' : symbol, style: context.text.titleSmall),
              Text(_vwapLine(price, vwap), key: const Key('liveMonitorVwap'), style: context.text.bodySmall),
            ],
          ),
          AppSpacing.gapSm,
          if (tranches.isEmpty)
            Text(
              // Unknown is not zero: no BASKET_STATUS yet is not "nothing open".
              positions == null ? 'The EA has not reported its positions yet.' : 'No EA positions open.',
              key: const Key('liveMonitorEmpty'),
              style: context.text.bodySmall,
            )
          else
            for (final t in tranches)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
                child: Row(
                  key: Key('liveMonitorTranche-${t.label}'),
                  children: [
                    SizedBox(width: 48, child: Text(t.label, style: context.text.titleSmall)),
                    Expanded(child: Text('${t.legs} ${t.legs == 1 ? 'leg' : 'legs'}', style: context.text.bodySmall)),
                    PnlText(t.floatingPnl, currency: currency),
                  ],
                ),
              ),
        ],
      ),
    );
  }

  /// "VWAP 3321.00 · 2.60 below" -- or a dash when either side is missing,
  /// never a made-up number.
  static String _vwapLine(double? price, double? vwap) {
    if (vwap == null) return 'VWAP —';
    final base = 'VWAP ${vwap.toStringAsFixed(2)}';
    if (price == null) return base;
    final diff = price - vwap;
    return '$base · ${diff.abs().toStringAsFixed(2)} ${diff >= 0 ? 'above' : 'below'}';
  }
}
