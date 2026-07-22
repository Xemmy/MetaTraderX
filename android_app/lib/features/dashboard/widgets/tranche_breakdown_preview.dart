import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/utils/risk_calculator.dart';
import '../../../core/utils/tranche_splitter.dart';
import '../providers/dashboard_providers.dart';

/// Live preview of how the current risk preset splits into the standard
/// Scalp TP1 / Structure TP2 / Runner tranches, given a trial stop loss and
/// tick value (both editable here since they're order-specific, not part of
/// the account snapshot).
class TrancheBreakdownPreview extends ConsumerStatefulWidget {
  const TrancheBreakdownPreview({super.key});

  @override
  ConsumerState<TrancheBreakdownPreview> createState() => _TrancheBreakdownPreviewState();
}

class _TrancheBreakdownPreviewState extends ConsumerState<TrancheBreakdownPreview> {
  final _stopLossController = TextEditingController(text: '200');
  final _tickValueController = TextEditingController(text: '1.00');

  @override
  void dispose() {
    _stopLossController.dispose();
    _tickValueController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dashboardState = ref.watch(dashboardProvider);
    final theme = Theme.of(context);

    final accountValue = dashboardState.equity ?? dashboardState.balance;
    final stopLossPoints = double.tryParse(_stopLossController.text);
    final tickValue = double.tryParse(_tickValueController.text);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Tranche Breakdown Preview', style: theme.textTheme.titleMedium),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _stopLossController,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Stop Loss (points)'),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _tickValueController,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Tick Value'),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            _buildBody(theme, accountValue, stopLossPoints, tickValue),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(ThemeData theme, double? accountValue, double? stopLossPoints, double? tickValue) {
    if (accountValue == null) {
      return const Text('Waiting for live account data...');
    }
    if (stopLossPoints == null || stopLossPoints <= 0 || tickValue == null || tickValue <= 0) {
      return const Text('Enter a valid stop loss and tick value to preview the split.');
    }

    final dashboardState = ref.read(dashboardProvider);
    final risk = RiskCalculator.calculateLotSize(
      accountValue: accountValue,
      riskPercent: dashboardState.riskPresetPercent,
      stopLossPoints: stopLossPoints,
      tickValue: tickValue,
    );
    final breakdown = TrancheSplitter.split(totalLots: risk.lotSize);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Risk amount: ${risk.riskAmount.toStringAsFixed(2)}   ·   Total lots: ${risk.lotSize.toStringAsFixed(2)}',
          style: theme.textTheme.bodyMedium,
        ),
        if (risk.isBelowBrokerMinimum)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              'Calculated size is below the broker minimum lot; risk exceeds the selected preset.',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
            ),
          ),
        const SizedBox(height: 12),
        for (final tranche in breakdown.tranches)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('${tranche.label} (${(tranche.percent * 100).toStringAsFixed(0)}%)'),
                Text('${tranche.lots.toStringAsFixed(2)} lots', style: theme.textTheme.titleSmall),
              ],
            ),
          ),
        if (!breakdown.isSplittable)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              "Position too small to split into three tranches at this broker's lot step.",
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
            ),
          ),
      ],
    );
  }
}
