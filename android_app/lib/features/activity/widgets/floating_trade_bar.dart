import 'package:flutter/material.dart';

import '../../../core/models/execute_order.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/grid_calculator.dart';
import '../../../core/utils/risk_calculator.dart';
import '../../dashboard/widgets/risk_preset_selector.dart';
import '../state/chart_order_draft.dart';
import '../../../core/utils/input_formatters.dart';

/// Mobile floating execution bar anchored to the bottom of the chart
/// screen (CLAUDE.md "Mobile Floating Execution Bar"): the compact
/// controls that aren't practical to drag on a phone (risk %, grid
/// levels, outer SL) plus a live preview of what dragging the on-chart
/// lines currently commits to -- Lot Size, Risk $/%, R:R Ratio for a
/// market order, or total lots/risk for a grid -- and the BUY/SELL/DEPLOY
/// GRID button itself.
///
/// Deliberately stateless and calculation-free beyond formatting: every
/// number it shows is either passed straight from [ChartOrderDraft] or
/// computed by [RiskCalculator]/[calculateGridPlan], the same engines the
/// EA-facing submit path uses, so the preview never drifts from what
/// actually gets sent.
class FloatingTradeBar extends StatelessWidget {
  const FloatingTradeBar({
    super.key,
    required this.symbol,
    required this.draft,
    required this.hasLivePrice,
    required this.entryPrice,
    required this.bid,
    required this.ask,
    required this.pipSize,
    required this.digits,
    required this.balance,
    required this.tickValue,
    required this.tickSize,
    required this.lotStep,
    required this.minLot,
    required this.maxLot,
    required this.connected,
    required this.submitting,
    required this.submitError,
    required this.outerSlController,
    required this.gridLevelsController,
    required this.onRiskChanged,
    required this.onOuterSlChanged,
    required this.onGridLevelsChanged,
    required this.onSubmitMarketOrder,
    required this.onSubmitGrid,
  });

  final String symbol;
  final ChartOrderDraft draft;
  final bool hasLivePrice;
  final double? entryPrice;
  final double? bid;
  final double? ask;
  final double? pipSize;
  final int digits;
  final double? balance;
  final double? tickValue;
  final double? tickSize;
  final double? lotStep;
  final double? minLot;
  final double? maxLot;
  final bool connected;
  final bool submitting;
  final String? submitError;
  final TextEditingController outerSlController;
  final TextEditingController gridLevelsController;
  final ValueChanged<double> onRiskChanged;
  final ValueChanged<double?> onOuterSlChanged;
  final ValueChanged<int> onGridLevelsChanged;
  final VoidCallback onSubmitMarketOrder;
  final VoidCallback onSubmitGrid;

  ({double cashAtRisk, double lotSize, double? riskReward})? _marketBreakdown() {
    if (balance == null || balance! <= 0 || entryPrice == null || draft.stopLoss == null) return null;
    if (tickValue == null || tickSize == null || tickSize! <= 0) return null;
    final distance = (entryPrice! - draft.stopLoss!).abs();
    if (distance <= 0) return null;
    try {
      // Ticks, not pips: see RiskCalculator.ticksForPriceDistance.
      final slTicks = RiskCalculator.ticksForPriceDistance(distance: distance, tickSize: tickSize!);
      final risk = RiskCalculator.calculateLotSize(
        accountValue: balance!,
        riskPercent: draft.riskPercent,
        stopLossPoints: slTicks,
        tickValue: tickValue!,
        lotStep: lotStep ?? 0.01,
        minLot: minLot ?? 0.01,
        maxLot: maxLot ?? 100.0,
      );
      final riskReward = RiskCalculator.calculateRiskRewardRatio(
        entry: entryPrice!,
        stopLoss: draft.stopLoss!,
        takeProfit: draft.takeProfit,
      );
      // Loss at the stop for the lot actually sent, not the requested budget.
      return (cashAtRisk: slTicks * tickValue! * risk.lotSize, lotSize: risk.lotSize, riskReward: riskReward);
    } catch (_) {
      return null;
    }
  }

  GridPlan? _gridPlan() {
    if (balance == null || balance! <= 0) return null;
    if (tickValue == null || tickSize == null || lotStep == null || minLot == null || maxLot == null) return null;
    final start = draft.rangeStart;
    final end = draft.rangeEnd;
    final outerSl = draft.outerSL;
    if (start == null || end == null || start == end || outerSl == null || outerSl <= 0) return null;
    if (draft.gridLevels < 2) return null;
    if (validateGridOuterStopLoss(direction: draft.side, outerStopLoss: outerSl, rangeStart: start, rangeEnd: end) != null) return null;
    try {
      return calculateGridPlan(
        balance: balance!,
        totalRiskPercent: draft.riskPercent,
        rangeStart: start,
        rangeEnd: end,
        gridLevels: draft.gridLevels,
        outerStopLoss: outerSl,
        tickValue: tickValue!,
        tickSize: tickSize!,
        lotStep: lotStep!,
        minLot: minLot!,
        maxLot: maxLot!,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isGrid = draft.strategy == ChartTradeStrategy.grid;
    final buyColor = context.tokens.positive;
    final sellColor = theme.colorScheme.error;

    return Material(
      color: theme.colorScheme.surface.withValues(alpha: 0.96),
      elevation: 8,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!hasLivePrice)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  'No live price for $symbol -- switch the chart to your EA\'s attached symbol to trade.',
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                ),
              ),
            if (!isGrid) ...[
              Text('Risk: ${draft.riskPercent.toStringAsFixed(1)}%', style: theme.textTheme.labelLarge),
              RiskPresetSelector(selectedPercent: draft.riskPercent, onChanged: onRiskChanged),
            ] else ...[
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: gridLevelsController,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Grid Levels', isDense: true),
                      onChanged: (v) {
                        final parsed = int.tryParse(v.trim());
                        if (parsed != null && parsed >= 2) onGridLevelsChanged(parsed);
                      },
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: outerSlController,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: decimalInputFormatters,
                      decoration: const InputDecoration(labelText: 'Outer SL (price)', isDense: true),
                      onChanged: (v) => onOuterSlChanged(double.tryParse(v.trim())),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text('Total Risk: ${draft.riskPercent.toStringAsFixed(1)}%', style: theme.textTheme.labelLarge),
              Slider(
                value: draft.riskPercent,
                min: 0.1,
                max: 20,
                divisions: 199,
                label: '${draft.riskPercent.toStringAsFixed(1)}%',
                onChanged: onRiskChanged,
              ),
            ],
            const SizedBox(height: 8),
            _MetricsRow(isGrid: isGrid, breakdown: _marketBreakdown(), gridPlan: _gridPlan(), gridLevelsRequested: draft.gridLevels),
            if (submitError != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(submitError!, style: TextStyle(color: theme.colorScheme.error)),
              ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                style: FilledButton.styleFrom(backgroundColor: isGrid ? null : (draft.side == OrderSide.buy ? buyColor : sellColor)),
                onPressed: connected && !submitting && hasLivePrice ? (isGrid ? onSubmitGrid : onSubmitMarketOrder) : null,
                child: Text(
                  !connected
                      ? 'Not connected'
                      : isGrid
                          ? 'DEPLOY GRID'
                          : (draft.side == OrderSide.buy ? 'BUY' : 'SELL'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Compact Lot Size / Risk $ / R:R / Grid Levels readout, per CLAUDE.md
/// Phase 2's "Display key metrics cleanly for phone screens".
class _MetricsRow extends StatelessWidget {
  const _MetricsRow({required this.isGrid, required this.breakdown, required this.gridPlan, required this.gridLevelsRequested});

  final bool isGrid;
  final ({double cashAtRisk, double lotSize, double? riskReward})? breakdown;
  final GridPlan? gridPlan;
  final int gridLevelsRequested;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final placeholder = Text(
      isGrid ? 'Set a valid range, grid levels, and outer SL to preview lot size.' : 'Set a stop loss to preview lot size.',
      style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
    );

    if (isGrid) {
      final plan = gridPlan;
      if (plan == null) return placeholder;
      return Wrap(
        spacing: 16,
        runSpacing: 4,
        children: [
          _Metric(label: 'LOT SIZE', value: plan.totalLots.toStringAsFixed(2)),
          _Metric(label: 'RISK \$', value: plan.totalRiskMoney.toStringAsFixed(2)),
          _Metric(label: 'GRID LEVELS', value: '${plan.levels.length}/$gridLevelsRequested'),
        ],
      );
    }

    final result = breakdown;
    if (result == null) return placeholder;
    return Wrap(
      spacing: 16,
      runSpacing: 4,
      children: [
        _Metric(label: 'LOT SIZE', value: result.lotSize.toStringAsFixed(2)),
        _Metric(label: 'RISK \$', value: result.cashAtRisk.toStringAsFixed(2)),
        _Metric(label: 'R:R', value: result.riskReward == null ? '--' : '1:${result.riskReward!.toStringAsFixed(2)}'),
      ],
    );
  }
}

class _Metric extends StatelessWidget {
  const _Metric({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.outline)),
        Text(value, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
      ],
    );
  }
}
