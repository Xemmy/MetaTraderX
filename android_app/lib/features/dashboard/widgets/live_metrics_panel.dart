import 'package:flutter/material.dart';

import '../../../widgets/metric_tile.dart';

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
        Expanded(child: MetricTile(label: 'Balance', value: _money(balance))),
        const SizedBox(width: 12),
        Expanded(child: MetricTile(label: 'Equity', value: _money(equity))),
        const SizedBox(width: 12),
        Expanded(child: MetricTile(label: 'Spread', value: _points(spread))),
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
