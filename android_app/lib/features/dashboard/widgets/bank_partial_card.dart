import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/connection_status.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/scale_out_percent.dart';
import '../../../widgets/app_section_card.dart';
import '../../../widgets/confirm_destructive_action.dart';
import '../providers/dashboard_providers.dart';

/// Dashboard "Bank Partial": the existing Scale Out command (SCALE_OUT) behind
/// three preset percentages, so profit can be banked without leaving the
/// screen. Same command, same EA scope rules and same confirm step as
/// Positions > Basket; the custom percentage still lives there.
class BankPartialCard extends ConsumerStatefulWidget {
  const BankPartialCard({super.key});

  static const presets = [25, 50, 75];

  @override
  ConsumerState<BankPartialCard> createState() => _BankPartialCardState();
}

class _BankPartialCardState extends ConsumerState<BankPartialCard> {
  int _percent = 50;

  @override
  Widget build(BuildContext context) {
    final connected = ref.watch(
      dashboardProvider.select((s) => s.connectionStatus == WebSocketConnectionStatus.connected),
    );
    return AppSectionCard(
      title: 'Bank partial',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: SegmentedButton<int>(
                  key: const Key('bankPartialPercent'),
                  showSelectedIcon: false,
                  segments: [for (final p in BankPartialCard.presets) ButtonSegment(value: p, label: Text('$p%'))],
                  selected: {_percent},
                  onSelectionChanged: (s) => setState(() => _percent = s.first),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              FilledButton(
                key: const Key('bankPartialSubmit'),
                onPressed: connected ? () => _submit(context) : null,
                child: const Text('Bank it'),
              ),
            ],
          ),
          AppSpacing.gapXs,
          Text('Closes that share of every open position\'s volume (Scale Out).', style: context.text.bodySmall),
        ],
      ),
    );
  }

  Future<void> _submit(BuildContext context) async {
    final percent = parseScaleOutPercent('$_percent');
    if (percent == null) return;
    final confirmed = await confirmDestructiveAction(
      context,
      title: 'Scale Out',
      body: 'Partially closes ${percent.toStringAsFixed(1)}% of every open position\'s volume at market.',
      danger: false,
    );
    if (!confirmed || !mounted) return;
    ref.read(dashboardProvider.notifier).scaleOut(percent);
  }
}
