import 'package:flutter/material.dart';

import '../../../core/models/basket_status.dart';
import '../../../core/models/execute_order.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/price_format.dart';
import '../../../core/utils/input_formatters.dart';

/// What the EA's automatic rescue abort will do, from the live
/// `EaRescueConfig.maxLossMoney` -- shared by the single-position Rescue
/// dialog and the bulk Hedge All dialog so the two can never state different
/// limits. Never invents a figure the EA has not reported.
String rescueAbortText(double? maxLossMoney, {bool plural = false}) {
  final it = plural ? 'each hedge' : 'the hedge';
  final pair = plural ? 'its pair' : 'the pair';
  if (maxLossMoney == null) {
    // This EA build hasn't reported its config yet.
    return 'The EA can auto-abort and flatten $it once $pair has lost a further amount set on the '
        'EA beyond where it starts, but this build has not reported that limit yet. You can also '
        'stop ${plural ? 'any of them' : 'it'} manually at any time.';
  }
  if (maxLossMoney > 0) {
    return 'The EA auto-aborts and flattens $it once $pair is ${maxLossMoney.toStringAsFixed(2)} '
        'worse than where it starts now. Either way, you can also stop ${plural ? 'any of them' : 'it'} '
        'manually at any time.';
  }
  // 0 is a real, deliberate setting -- the entire safety story turns on
  // saying so rather than leaving it implied.
  return 'No automatic abort is configured on the EA — you are the only stop on '
      '${plural ? 'these rescues' : 'this rescue'}.';
}

/// The "Start a rescue hedge?" confirm dialog, shared by every card that can
/// offer a Rescue action -- [UnmanagedPositionCard] (hand-opened/foreign-EA
/// positions) and [TranchePositionRow] (an app-opened tranche leg the EA has
/// opted into adopting via InpRescueAdoptOwnTranche). The content is generic
/// over [BasketPosition]'s own fields (symbol, direction, volume,
/// rescueSlDistance) with nothing hand-opened-specific in it, so extracting
/// it here rather than duplicating it keeps the copy -- and any future
/// change to it -- in exactly one place.
Future<void> showRescueArmDialog(
  BuildContext context, {
  required BasketPosition position,
  required void Function(int ticket, double netTargetMoney, double? hedgeSlDistance, bool deleverage)
      onArmRescue,
  /// From `EaRescueConfig.maxLossMoney`, already live in app state. Null
  /// means the EA hasn't reported its config yet; 0 means the trader
  /// configured no automatic abort at all -- both are stated honestly
  /// rather than falling back to a plausible-looking invented figure.
  double? maxLossMoney,
}) async {
  final loss = position.floatingPnl + position.swap + position.commission;
  final eaDistance = position.rescueSlDistance;
  // Captured via onChanged rather than a TextEditingController: the
  // controller would have to outlive the dialog's exit animation and be
  // disposed afterwards, and getting that wrong tears the focus scope.
  // There is no initial value to seed, so the controller buys nothing.
  var slText = '';
  // Opt-in, and starts OFF every time rather than remembering a previous
  // answer: this is the one switch here that closes part of the trader's
  // own position, so it should be chosen deliberately each time rather
  // than inherited from whatever the last rescue used.
  var deleverage = false;
  final lossColor = context.tokens.negative;

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setDialogState) {
        final theme = Theme.of(dialogContext);
        return AlertDialog(
          title: const Text('Start a rescue hedge?'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // The two numbers, side by side, first. This is a choice
                // between them -- not a promise of recovery.
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Loss now', style: theme.textTheme.labelSmall),
                        Text(
                          loss.toStringAsFixed(2),
                          style: theme.textTheme.titleLarge?.copyWith(color: lossColor),
                        ),
                      ],
                    ),
                    const Icon(Icons.arrow_forward, size: 18),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text('Target', style: theme.textTheme.labelSmall),
                        Text('flat', style: theme.textTheme.titleLarge),
                      ],
                    ),
                  ],
                ),
                const Divider(height: 24),
                Text(
                  'A hedge does not reduce this loss. It FREEZES it — and costs '
                  'spread, a second commission, and swap on both legs to do so, '
                  'so the number gets slightly worse straight away.',
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: 8),
                Text(
                  'It only improves if price swings enough for the EA to bank '
                  'profit from the hedge repeatedly. In a one-way trend it '
                  'cannot work.',
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.errorContainer.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(Icons.warning_amber_rounded, size: 18),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          rescueAbortText(maxLossMoney),
                          style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  'It will open a ${position.direction == OrderSide.buy ? 'SELL' : 'BUY'} of '
                  '${position.volume?.toStringAsFixed(2) ?? '?'} lots on ${position.symbol}, '
                  'with a stop, and close both sides once they net back to flat.',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                // The stop the hedge will actually carry. Worth showing
                // rather than leaving implied: it is scaled off the symbol's
                // own ATR, so it is a very different number on gold than on
                // BTC, and "with a stop" above says nothing about where.
                Text('Hedge stop distance', style: theme.textTheme.labelSmall),
                Text(
                  eaDistance == null
                      ? 'The EA\'s default'
                      : '${formatQuoteDistance(eaDistance)} of ${position.symbol} price movement',
                  style: theme.textTheme.bodyMedium,
                ),
                Text(
                  eaDistance == null
                      // Never invent a figure here. This EA build does not
                      // report the number, and printing a plausible-looking
                      // one the hedge then contradicts is worse than saying
                      // nothing.
                      ? 'This EA build does not report it. Leave the box empty to use '
                          'whatever it decides, or set your own.'
                      : 'Scaled from this symbol\'s own ATR. Override only if you know '
                          'why — too tight and the broker rejects the hedge outright.',
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
                ),
                const SizedBox(height: 8),
                TextField(
                  onChanged: (value) => slText = value,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: decimalInputFormatters,
                  decoration: InputDecoration(
                    isDense: true,
                    border: const OutlineInputBorder(),
                    labelText: 'Override stop distance',
                    hintText: eaDistance == null ? 'optional' : formatQuoteDistance(eaDistance),
                  ),
                ),
                const Divider(height: 24),
                // Deliberately worded around what it COSTS, not what it
                // gains. Everything else in this feature only ever opens a
                // hedge against the position; this is the one option that
                // closes part of the position itself, and the loss on that
                // part stops being on paper.
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: deleverage,
                  onChanged: (value) => setDialogState(() => deleverage = value),
                  title: const Text('Shrink the position as it banks'),
                  subtitle: Text(
                    'Spends profit the hedge banks on closing part of your '
                    '${position.volume?.toStringAsFixed(2) ?? '?'} lots for good. That '
                    'TAKES that share of the loss — it stops being on paper — but what '
                    'is left is a smaller position, using less margin and paying less '
                    'swap each night. Off means the loss stays frozen at full size and '
                    'banked profit just accumulates against it.',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Start rescue')),
          ],
        );
      },
    ),
  );

  // A blank or unparseable box means "use the EA's own default", which is
  // the same thing arming used to do unconditionally -- so the field can
  // only ever add an instruction, never lose one.
  final override = double.tryParse(slText.trim());
  if (confirmed == true) {
    onArmRescue(
      position.ticket,
      0,
      override != null && override > 0 ? override : null,
      deleverage,
    );
  }
}
