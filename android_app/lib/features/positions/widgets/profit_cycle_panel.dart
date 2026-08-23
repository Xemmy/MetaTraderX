import 'package:flutter/material.dart';

import '../../../core/models/profit_cycle.dart';
import '../../../core/theme/theme_context.dart';
import 'position_group_card.dart' show InfoChip;

/// Live state of a running Profit Cycle, plus the only stop it has.
///
/// The layout is deliberate. Net cash effect comes FIRST and carries the
/// colour; shaved volume sits under it as supporting detail. Shaved volume
/// alone reads as progress even while the account goes backwards -- a cycle
/// whose scalps lose money still accumulates it from the wins -- so the
/// number that says whether it was earned leads.
class ProfitCyclePanel extends StatelessWidget {
  const ProfitCyclePanel({super.key, required this.cycle, required this.enabled, required this.onStop});

  final ProfitCycleEntry cycle;
  final bool enabled;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final progress = cycle.progress;
    final underwater = cycle.isUnderwater;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.autorenew, size: 16, color: tokens.brand),
            const SizedBox(width: 6),
            Text(
              'Profit Cycle — ${cycle.state.name.toUpperCase()}',
              style: theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600),
            ),
            const Spacer(),
            if (cycle.openScalps > 0)
              Text(
                '${cycle.openScalps} scalp${cycle.openScalps == 1 ? '' : 's'} open',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
              ),
          ],
        ),
        // Hidden until it has something to say, same discipline as every
        // other conditional line in this panel and in RescuePanel. Without
        // this, a stalled cycle read as RUNNING / 0 scalps open indefinitely
        // with no way to tell "nothing to do right now" apart from
        // "something is blocking this" -- the reason went only to the VPS
        // log.
        if (cycle.stallReason case final reason? when reason.isNotEmpty) ...[
          const SizedBox(height: 6),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.pause_circle_outline, size: 14, color: theme.colorScheme.outline),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Waiting: $reason',
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 10),

        // The headline number.
        Text('Net so far', style: theme.textTheme.labelSmall),
        Text(
          cycle.netCashEffect.toStringAsFixed(2),
          style: theme.textTheme.titleLarge?.copyWith(
            color: underwater ? tokens.negative : tokens.positive,
            fontWeight: FontWeight.w700,
          ),
        ),
        Text(
          underwater
              ? 'The scalps have cost more than they have bought back so far.'
              : 'Scalps banked, less the loss they converted.',
          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
        ),

        const SizedBox(height: 12),
        Text(
          'Shaved ${cycle.shavedVolume.toStringAsFixed(2)} of '
          '${cycle.targetVolumeAtStart.toStringAsFixed(2)} lots',
          style: theme.textTheme.bodyMedium,
        ),
        if (progress != null) ...[
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 6,
              backgroundColor: theme.colorScheme.surfaceContainerHighest,
              valueColor: AlwaysStoppedAnimation(underwater ? tokens.brand : tokens.positive),
            ),
          ),
        ],

        const SizedBox(height: 10),
        Wrap(
          spacing: 12,
          runSpacing: 4,
          children: [
            InfoChip(label: '${cycle.scalpsOpened} scalp${cycle.scalpsOpened == 1 ? '' : 's'} opened'),
            InfoChip(label: 'Scalps ${cycle.scalpsWon}W / ${cycle.scalpsLost}L'),
            InfoChip(label: 'Scalp P&L ${cycle.scalpPnl.toStringAsFixed(2)}'),
            InfoChip(label: 'Kept ${cycle.equityBuffer.toStringAsFixed(2)}'),
            if (cycle.creditBuffer > 0)
              InfoChip(label: 'Waiting ${cycle.creditBuffer.toStringAsFixed(2)}'),
          ],
        ),

        const SizedBox(height: 10),
        Text(
          cycle.hasAutomaticAbort
              ? 'Stops itself if the scalps lose ${cycle.maxScalpLossMoney.toStringAsFixed(2)} overall.'
              // 0 is a real setting, not a missing one, and the difference
              // is the whole safety story -- so it is stated rather than
              // left as an absent line.
              : 'No automatic stop — you are the only stop on this cycle.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: cycle.hasAutomaticAbort ? theme.colorScheme.outline : tokens.negative,
            fontWeight: cycle.hasAutomaticAbort ? null : FontWeight.w600,
          ),
        ),

        const SizedBox(height: 10),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: enabled ? onStop : null,
            icon: const Icon(Icons.stop_circle_outlined, size: 16),
            label: const Text('Stop Cycle'),
          ),
        ),
      ],
    );
  }
}
