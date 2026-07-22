import 'package:flutter/material.dart';

class LiveMetricsPanel extends StatelessWidget {
  const LiveMetricsPanel({
    super.key,
    required this.balance,
    required this.equity,
    required this.spread,
    required this.currency,
  });

  final double? balance;
  final double? equity;
  final double? spread;
  final String? currency;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(child: _MetricTile(label: 'Balance', value: _money(balance))),
        const SizedBox(width: 12),
        Expanded(child: _MetricTile(label: 'Equity', value: _money(equity))),
        const SizedBox(width: 12),
        Expanded(child: _MetricTile(label: 'Spread', value: _points(spread))),
      ],
    );
  }

  String _money(double? value) {
    if (value == null) return '--';
    final suffix = currency ?? '';
    return '${value.toStringAsFixed(2)} $suffix'.trim();
  }

  String _points(double? value) {
    if (value == null) return '--';
    return value.toStringAsFixed(1);
  }
}

class _MetricTile extends StatelessWidget {
  const _MetricTile({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: theme.textTheme.labelMedium?.copyWith(color: theme.colorScheme.outline)),
            const SizedBox(height: 4),
            Text(value, style: theme.textTheme.titleMedium),
          ],
        ),
      ),
    );
  }
}
