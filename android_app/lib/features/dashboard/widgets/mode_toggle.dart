import 'package:flutter/material.dart';

import '../../../core/models/trade_mode.dart';

class ModeToggle extends StatelessWidget {
  const ModeToggle({super.key, required this.mode, required this.onChanged});

  final TradeMode mode;
  final ValueChanged<TradeMode> onChanged;

  @override
  Widget build(BuildContext context) {
    return SegmentedButton<TradeMode>(
      segments: const [
        ButtonSegment(
          value: TradeMode.manualExecution,
          label: Text('Manual Execution'),
          icon: Icon(Icons.pan_tool_alt_outlined),
        ),
        ButtonSegment(
          value: TradeMode.autoStrategy,
          label: Text('Auto-Strategy'),
          icon: Icon(Icons.auto_awesome_outlined),
        ),
      ],
      selected: {mode},
      onSelectionChanged: (selection) => onChanged(selection.first),
    );
  }
}
