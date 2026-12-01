import 'package:flutter/material.dart';

import '../../../core/models/deploy_strategy_x.dart';
import '../../../core/utils/fixed_lot_grid_calculator.dart';
import '../../../core/utils/format_money.dart';
import '../../../core/utils/input_formatters.dart';
import 'feature_info_icon.dart';

/// Risk presets a fixed-lot grid offers as one-tap chips. Each fills the
/// editable percent field; Half and Full are the two whole-balance tiers
/// (DEPLOY_STRATEGY_X.riskTier).
const List<double> kFixedLotRiskChips = [5, 10, 15];

/// Largest percent an ordinary (untiered) grid may carry: the schema's limit
/// before tiers, mirrored by the bridge (checkGridRiskTier) and the EA.
const double kUntieredGridMaxRiskPercent = 20;

/// The tier a typed percent stands for: 50 is Half, 100 is Full, anything
/// else is an ordinary grid.
GridRiskTier? riskTierForPercent(double? percent) {
  if (percent == null) return null;
  for (final tier in GridRiskTier.values) {
    if ((percent - tier.percent).abs() < 1e-9) return tier;
  }
  return null;
}

/// Why a typed fixed-lot risk percent can't be sent, or null when it can.
String? validateFixedLotRiskPercent(double? percent) {
  if (percent == null || percent <= 0) return 'Enter a risk %';
  if (riskTierForPercent(percent) != null) return null;
  if (percent > kUntieredGridMaxRiskPercent) {
    return 'Up to ${kUntieredGridMaxRiskPercent.toStringAsFixed(0)}%, or Half (50%) / Full (100%)';
  }
  return null;
}

/// Lot-per-order field and risk chips for the X Grid form's "Fixed lot" mode.
class FixedLotGridInputs extends StatelessWidget {
  const FixedLotGridInputs({
    super.key,
    required this.lotController,
    required this.riskController,
    required this.onRiskChip,
  });

  final TextEditingController lotController;
  final TextEditingController riskController;
  final ValueChanged<double> onRiskChip;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final typed = double.tryParse(riskController.text.trim());
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextFormField(
                key: const ValueKey('fixed-lot-per-order'),
                controller: lotController,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: decimalInputFormatters,
                decoration: const InputDecoration(labelText: 'Lot per order', helperText: 'every order the same'),
                validator: (value) {
                  final lot = double.tryParse(value?.trim() ?? '');
                  if (lot == null || lot <= 0) return 'Enter a lot size';
                  if (lot > maxFixedLotPerOrder) {
                    return 'At most ${maxFixedLotPerOrder.toStringAsFixed(0)} lot per order';
                  }
                  return null;
                },
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextFormField(
                key: const ValueKey('fixed-lot-risk'),
                controller: riskController,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: decimalInputFormatters,
                decoration: const InputDecoration(
                  labelText: 'Max loss at SL',
                  suffixText: '%',
                  helperText: 'of balance',
                ),
                validator: (value) => validateFixedLotRiskPercent(double.tryParse(value?.trim() ?? '')),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final percent in kFixedLotRiskChips)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: Text('${percent.toStringAsFixed(0)}%'),
                          selected: typed != null && (typed - percent).abs() < 1e-9,
                          onSelected: (_) => onRiskChip(percent),
                        ),
                      ),
                    for (final tier in GridRiskTier.values)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          key: ValueKey('fixed-lot-tier-${tier.wireValue}'),
                          label: Text(
                            '${tier == GridRiskTier.half ? 'Half' : 'Full'} ${tier.percent.toStringAsFixed(0)}%',
                          ),
                          selected: riskTierForPercent(typed) == tier,
                          selectedColor: theme.colorScheme.errorContainer,
                          onSelected: (_) => onRiskChip(tier.percent),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const FeatureInfoIcon(
              title: 'Fixed lot per order',
              explanation:
                  'Every order in the range gets the lot you type, and the app places as many orders as fit: '
                  'the most that, all filled and stopped out at the Outer SL, lose no more than your max loss, '
                  'and still leave the account above the broker\'s stop-out at the SL -- so the SL, not the '
                  'broker, ends the trade. Up to 20% is an ordinary grid. Half (50%) and Full (100%) risk that '
                  'share of the balance on purpose and ask for an extra confirmation; Full also pauses the EA '
                  'drawdown kill switch until the grid is closed.',
              example:
                  'Gold buy 3607-3602, SL 3594, 0.05 lots, balance 1,000. Half fits 9 orders (0.45 lots) '
                  'and loses about 473 at the SL; 15% fits 2.',
            ),
          ],
        ),
      ],
    );
  }
}

/// What a fixed-lot grid will do, before it is sent.
class FixedLotGridPreview extends StatelessWidget {
  const FixedLotGridPreview({
    super.key,
    required this.result,
    required this.currency,
    required this.digits,
    required this.riskPercent,
    required this.isBuy,
    this.killSwitchPercent,
    this.tp1,
    this.tp2,
    this.tp3,
  });

  /// Null while a field the sizer needs is still blank.
  final FixedLotGridResult? result;
  final String? currency;
  final int digits;
  final double? riskPercent;

  /// Orders are listed nearest the market first: top down for BUY, bottom up for SELL.
  final bool isBuy;

  /// The EA's live drawdown kill-switch ceiling, when known and enabled.
  final double? killSwitchPercent;
  final double? tp1;
  final double? tp2;
  final double? tp3;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline);
    final error = theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.error);
    final r = result;
    final plan = r?.plan;
    final List<Widget> lines;
    if (r == null) {
      lines = [Text('Fill in the range, Outer SL, lot and max loss to see how many orders fit.', style: muted)];
    } else if (plan == null) {
      lines = [Text(_errorText(r.error!), key: const ValueKey('fixed-lot-preview-error'), style: error)];
    } else {
      final tier = riskTierForPercent(riskPercent);
      final names = plan.partCounts.length == 4 ? ['TP1', 'TP2', 'TP3', 'open'] : ['TP1', 'TP2', 'TP3'];
      final tps = [tp1, tp2, tp3];
      final split = [
        for (var i = 0; i < plan.partCounts.length; i++)
          if (plan.partCounts[i] > 0)
            '${plan.partCounts[i]} ${i < 3 && tps[i] == null ? '${names[i]} (no TP)' : names[i]}',
      ].join(' · ');
      final ks = killSwitchPercent;
      lines = [
        Text(
          '${plan.gridLevels} orders × ${plan.lotPerLevel.toStringAsFixed(2)} = ${plan.totalLots.toStringAsFixed(2)} lots, '
          '${(isBuy ? plan.levels.last : plan.levels.first).toStringAsFixed(digits)} → '
          '${(isBuy ? plan.levels.first : plan.levels.last).toStringAsFixed(digits)}',
          key: const ValueKey('fixed-lot-preview-orders'),
          style: theme.textTheme.titleSmall,
        ),
        const SizedBox(height: 4),
        Text(
          'Loses ${formatMoney(plan.lossAtSl, currency)} (${plan.effectiveRiskPercent.toStringAsFixed(1)}%) at the SL if every order fills',
        ),
        Text('Survives to the SL: the broker stop-out is not reached', style: muted),
        Text('Split: $split', style: muted),
        Text(_limitText(plan.limitedBy), style: muted),
        if (tier != GridRiskTier.full && ks != null && ks > 0 && plan.effectiveRiskPercent >= ks)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              'Your drawdown kill switch (${ks.toStringAsFixed(0)}%) would close this grid before the SL. '
              'Raise it in EA Tuning, or use Full, which pauses it.',
              key: const ValueKey('fixed-lot-kill-switch-warning'),
              style: error,
            ),
          ),
        if (tier == GridRiskTier.full)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text('Full: the EA kill switch is paused until every order of this grid is closed.', style: error),
          ),
      ];
    }
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: lines),
      ),
    );
  }

  static String _errorText(FixedLotGridError error) => switch (error) {
    FixedLotGridError.missingData => 'Waiting for the live price and account data for this symbol.',
    FixedLotGridError.badRange => 'Range Start and Range End must be two different prices.',
    FixedLotGridError.slWrongSide =>
      'The Outer SL must be beyond the whole range (below it for BUY, above it for SELL).',
    FixedLotGridError.invalidLot =>
      'This lot is not a size the broker accepts for this symbol (check its step, minimum and maximum).',
    FixedLotGridError.tooFew =>
      'Fewer than 2 orders of this lot fit: lower the lot, raise the max loss, or move the SL closer.',
  };

  static String _limitText(FixedLotGridLimit limit) => switch (limit) {
    FixedLotGridLimit.risk => 'One more order would lose more than your max loss at the SL.',
    FixedLotGridLimit.margin => 'One more order would run out of free margin on the way down.',
    FixedLotGridLimit.stopOut => 'One more order would let the broker stop the account out before the SL.',
    FixedLotGridLimit.orderCap => 'Limited by the order cap (500, or the broker\'s pending-order limit).',
    FixedLotGridLimit.spacing => 'The range has no room for more orders one price tick apart.',
  };
}
