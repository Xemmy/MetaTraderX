import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/utils/distance_preview.dart';
import '../../dashboard/providers/dashboard_providers.dart';

/// A live, read-only line under a numeric field that turns what the trader is
/// typing (pips / points / price units) into an actual price distance on a real
/// symbol, so "20 pips" is never abstract. Draws nothing when the typed value
/// is empty/invalid or no symbol data has arrived yet.
class DistancePreviewLine extends ConsumerWidget {
  const DistancePreviewLine({super.key, required this.controller, required this.unit});

  final TextEditingController controller;
  final PreviewUnit unit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(dashboardProvider);
    final symbol = pickPreviewSymbol(
      positionSymbols: [for (final p in state.basketStatus?.positions ?? const []) p.symbol],
      infoFor: state.symbolInfoForSymbol,
      tickFor: state.tickForSymbol,
      chartInfo: state.symbolInfo,
      chartTick: state.latestTick,
    );
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: controller,
      builder: (context, value, _) {
        final text = describeDistance(
          value: double.tryParse(value.text.trim().replaceAll(',', '.')),
          unit: unit,
          symbol: symbol,
        );
        if (text == null) return const SizedBox.shrink();
        final theme = Theme.of(context);
        return Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.visibility_outlined, size: 14, color: theme.colorScheme.primary),
              const SizedBox(width: 6),
              Expanded(child: Text(text, style: theme.textTheme.bodySmall)),
            ],
          ),
        );
      },
    );
  }
}
