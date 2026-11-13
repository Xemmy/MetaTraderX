import 'package:flutter/material.dart';

import '../../../core/models/rescue_hedge.dart';
import '../../../core/models/rescue_status.dart';
import '../../../core/theme/theme_context.dart';
import '../../dashboard/widgets/feature_info_icon.dart';

/// Live state of a running rescue, plus the only stop it has.
class RescuePanel extends StatelessWidget {
  const RescuePanel({
    super.key,
    required this.rescue,
    required this.enabled,
    required this.onEnd,
    this.maxHedgesCeiling,
  });

  final RescueEntry rescue;
  final bool enabled;
  final void Function(RescueMode mode) onEnd;

  /// From `EaRescueConfig.maxHedgesCeiling` (default 12) -- the ceiling that
  /// aborts a whipsawing rescue first. Null while the EA's config hasn't
  /// reported yet, in which case [rescue.hedgesOpened] renders as a bare
  /// count rather than a misleading `/null`.
  final int? maxHedgesCeiling;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final progress = rescue.progress;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.shield, size: 16, color: theme.colorScheme.primary),
            const SizedBox(width: 6),
            Text(
              'Rescue — ${rescue.state.name.toUpperCase()}',
              style: theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700),
            ),
            const Spacer(),
            Text(
              rescue.isFrozen ? 'hedged' : 'unhedged',
              style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (progress != null) ...[
          LinearProgressIndicator(value: progress),
          const SizedBox(height: 8),
        ],
        Text(
          'Started at ${rescue.baselineNet.toStringAsFixed(2)}  ·  '
          'now ${rescue.net.toStringAsFixed(2)}  ·  '
          'target ${rescue.netTarget.toStringAsFixed(2)}',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 2),
        Text(
          'banked ${rescue.bankedProfit.toStringAsFixed(2)}  ·  '
          '${rescue.cycles}/${rescue.maxCycles} cycles  ·  '
          '${rescue.hedgesOpened}${maxHedgesCeiling != null ? '/$maxHedgesCeiling' : ''} hedge(s) opened',
          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
        // Which leg is where -- the most-wanted number while a pair is
        // frozen, and invisible before now: the panel only ever showed the
        // combined net. Gated on isFrozen because hostFloating/hedgeFloating
        // read as 0/0 before a hedge exists, which is not worth a line.
        if (rescue.isFrozen) ...[
          const SizedBox(height: 2),
          Text(
            'hedge #${rescue.hedgeTicket} (${rescue.hedgeVolume.toStringAsFixed(2)} lots)  ·  '
            'host ${rescue.hostFloating.toStringAsFixed(2)}  ·  '
            'hedge ${rescue.hedgeFloating.toStringAsFixed(2)}',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ],
        // The cost of staying frozen, shown beside the banked figure rather
        // than netted into it. This is what the harvests are racing, and it
        // keeps climbing every night both legs stay open.
        if (rescue.bankedCost != 0) ...[
          const SizedBox(height: 2),
          Text(
            'of which ${rescue.bankedCost.toStringAsFixed(2)} went on commission and swap',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
          ),
        ],
        // Only shown once it has actually happened. Both halves together,
        // deliberately: the lots retired look like pure progress on their
        // own, and the realized figure beside them is what that cost.
        if (rescue.hasDeleveraged) ...[
          const SizedBox(height: 2),
          Text(
            '${rescue.shavedVolume.toStringAsFixed(2)} lots retired for good  ·  '
            '${rescue.lossRealized.toStringAsFixed(2)} of the loss taken',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.tertiary),
          ),
          const SizedBox(height: 2),
          Text(
            'now holding ${rescue.hostVolume.toStringAsFixed(2)} lots  ·  '
            '${rescue.realizedHostPnl.toStringAsFixed(2)} realized on the host',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ],
        // Cash banked from a harvest but not yet enough to buy a whole lot
        // step -- money sitting in limbo that was previously invisible.
        if (rescue.creditBuffer != 0) ...[
          const SizedBox(height: 2),
          Text(
            '${rescue.creditBuffer.toStringAsFixed(2)} banked, not yet enough for a lot step',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ],
        if (rescue.harvestArmed && rescue.isFrozen) ...[
          const SizedBox(height: 2),
          Text(
            'hedge peaked at ${rescue.hedgePeak.toStringAsFixed(2)} — a retrace now banks it',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ],
        const SizedBox(height: 2),
        Text(
          rescue.remaining > 0 ? '${rescue.remaining.toStringAsFixed(2)} still to earn' : 'target reached',
          style: theme.textTheme.bodySmall?.copyWith(
            color: rescue.remaining > 0 ? theme.colorScheme.onSurfaceVariant : context.tokens.positive,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: FilledButton.tonalIcon(
                onPressed: enabled ? () => _confirmEnd(context) : null,
                icon: const Icon(Icons.stop_circle_outlined, size: 18),
                label: const Text('Stop rescue'),
              ),
            ),
            const SizedBox(width: 8),
            const FeatureInfoIcon(
              title: 'Rescue Hedge',
              helpId: 'rescue_hedge',
              explanation:
                  'The EA has opened a position on the opposite side of your trade, so the '
                  'two together stop moving — your loss is frozen rather than growing.\n\n'
                  'As price moves in the hedge\'s favour, the hedge\'s trailing stop follows '
                  'it. When price turns back, that stop takes the hedge out at a profit, and '
                  'the EA banks it. If price then moves against you again, it opens a fresh '
                  'hedge. Each round adds to "banked".\n\n'
                  'Once banked profit plus what both sides are floating reaches the target, '
                  'both positions close and you are out.\n\n'
                  'What this costs: spread and commission on every hedge it opens, plus swap '
                  'on both legs overnight. In a market that only trends one way, the rounds '
                  'never come and those costs are all you get.',
              example:
                  'Hand-opened BUY 0.5 gold, floating -200. The EA sells 0.5 gold, freezing '
                  'the pair. Price falls another 80, the hedge\'s stop trails down behind it, '
                  'price bounces and the stop banks +75. Now the buy is recovering on its own '
                  'and 75 is already banked. Repeat until banked plus floating reaches 0, '
                  'then both close.',
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _confirmEnd(BuildContext context) async {
    // Three genuinely different endings, so the trader picks rather than the
    // app guessing which one "cancel" meant.
    final mode = await showDialog<RescueMode>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: const Text('Stop the rescue how?'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.of(dialogContext).pop(RescueMode.flattenHedge),
            child: const ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('Close the hedge only'),
              subtitle: Text(
                'Puts you back exactly where you were before the rescue: your '
                'original position, unhedged and free to move again.',
              ),
            ),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.of(dialogContext).pop(RescueMode.flattenBoth),
            child: const ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('Close both sides'),
              subtitle: Text('Takes the loss as it stands right now and leaves you flat.'),
            ),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.of(dialogContext).pop(RescueMode.release),
            child: const ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('Just stop managing'),
              subtitle: Text(
                'Leaves BOTH positions open with nothing watching them. The '
                'hedge keeps its stop but nobody will harvest or re-open it.',
              ),
            ),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Center(child: Text('Cancel')),
          ),
        ],
      ),
    );
    if (mode != null) onEnd(mode);
  }
}

/// "The EA refused, here is what it said" -- a general display surface, not
/// a switch. Rescue and Profit Cycle rejection payloads carry free-text
/// only, no machine-readable code, so this can show the reason but never
/// branch on it. Shared by [UnmanagedPositionCard] and [TranchePositionRow],
/// the two places a rescue can be armed and refused.
class RejectionBanner extends StatelessWidget {
  const RejectionBanner({super.key, required this.reason});

  final String reason;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: theme.colorScheme.errorContainer.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.error_outline, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'The EA refused: $reason',
              style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}

/// A rescue or Profit Cycle that just ENDED, shown where its panel used to
/// be before it left RESCUE_STATUS/PROFIT_CYCLE_STATUS by absence -- without
/// this the card just reverts to buttons, and e.g. TARGET_REACHED ("it
/// worked") and LOSS_LIMIT ("it gave up") are indistinguishable. Shared by
/// [UnmanagedPositionCard] and [TranchePositionRow], same as
/// [RejectionBanner].
class EndedBanner extends StatelessWidget {
  const EndedBanner({super.key, required this.message, required this.succeeded});

  final String message;
  final bool succeeded;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = succeeded ? context.tokens.positive : theme.colorScheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(succeeded ? Icons.check_circle_outline : Icons.flag_outlined, size: 18, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(message, style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
  }
}
