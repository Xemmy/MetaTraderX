import 'package:flutter/material.dart';

import '../state/dashboard_state.dart';

class RiskPresetSelector extends StatelessWidget {
  const RiskPresetSelector({super.key, required this.selectedPercent, required this.onChanged});

  final double selectedPercent;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      children: [
        for (final preset in DashboardState.riskPresets)
          ChoiceChip(
            label: Text('${preset.toStringAsFixed(1)}%'),
            selected: selectedPercent == preset,
            onSelected: (_) => onChanged(preset),
          ),
      ],
    );
  }
}
