import 'package:flutter/material.dart';

import '../../../core/models/basket_status.dart';
import '../../../core/models/execute_order.dart';
import '../../../core/models/profit_cycle.dart';
import '../../../core/models/rescue_hedge.dart';
import '../../../core/models/rescue_status.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/price_format.dart';
import '../../../core/utils/profit_cycle_calculator.dart';
import '../../dashboard/widgets/feature_info_icon.dart';
import 'profit_cycle_panel.dart';
import 'rescue_panel.dart';

/// Why hedging is unavailable on this account, or null when it is fine.
String hedgeUnavailableReasonFor(String? marginMode) {
  switch (marginMode) {
    case 'NETTING':
      return 'This is a netting account: a sell against your buy would close '
          'it, not hedge it. Use Reduce instead.';
    case 'EXCHANGE':
      return 'This is an exchange-mode account: it holds one net position per '
          'symbol, so a hedge cannot sit alongside. Use Reduce instead.';
    default:
      return 'The account margin mode is unknown — update and restart the EA '
          'so it can report whether hedging is supported.';
  }
}

/// Heading for the not-EA-managed positions section, plus the bulk "Hedge
/// All" action for arming a rescue on every eligible position at once.
class UnmanagedSectionHeader extends StatelessWidget {
  const UnmanagedSectionHeader({
    super.key,
    required this.count,
    required this.truncated,
    required this.eligiblePositions,
    required this.canHedge,
    required this.hedgeUnavailableReason,
    required this.showRescue,
    required this.enabled,
    required this.onHedgeAll,
  });

  final int count;
  final bool truncated;

  /// Hand-opened positions with no rescue already running -- what "Hedge
  /// All" actually acts on. A position another EA owns is never included:
  /// only a genuinely hand-opened one is safe to adopt (see
  /// BasketPosition.isHandOpened), and one already under a rescue would
  /// just be re-armed on top of itself.
  final List<BasketPosition> eligiblePositions;
  final bool canHedge;
  final String hedgeUnavailableReason;
  final bool showRescue;
  final bool enabled;
  final void Function(List<int> tickets) onHedgeAll;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 4, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.pan_tool_outlined, size: 18, color: theme.colorScheme.onSurfaceVariant),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  truncated
                      ? 'Not EA-managed ($count shown, more open)'
                      : 'Not EA-managed ($count)',
                  style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              const FeatureInfoIcon(
                title: 'Not EA-managed positions',
                explanation:
                    'These are positions the EA can see but does not own — trades you opened '
                    'by hand in the MT5 terminal, or ones belonging to a different EA on the '
                    'same terminal.\n\n'
                    'The EA deliberately never touches a position it did not open. That is why '
                    'these cards carry no Close, Modify SL/TP or Scale In buttons: every basket '
                    'command (Close All, Nuke All, Scale Out) skips them by design, so a button '
                    'here would silently do nothing.\n\n'
                    'They are shown so their real exposure is visible alongside the EA\'s own, '
                    'and so a Rescue Hedge can be offered on one.',
                example:
                    'You open 0.5 lot BUY XAUUSD by hand. It appears here, and its floating P&L '
                    'counts toward the account total — but pressing Close All still closes only '
                    'the EA\'s own trades and leaves this one exactly where it is.',
              ),
            ],
          ),
          if (showRescue && eligiblePositions.isNotEmpty) ...[
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerLeft,
              child: canHedge
                  ? OutlinedButton.icon(
                      onPressed: enabled ? () => _confirmHedgeAll(context) : null,
                      icon: const Icon(Icons.shield_outlined, size: 16),
                      label: Text('Hedge All (${eligiblePositions.length})'),
                    )
                  : Tooltip(
                      message: hedgeUnavailableReason,
                      child: OutlinedButton.icon(
                        onPressed: null,
                        icon: const Icon(Icons.shield_outlined, size: 16),
                        label: Text('Hedge All N/A (${eligiblePositions.length})'),
                      ),
                    ),
            ),
          ],
        ],
      ),
    );
  }

  /// One tap arms an independent rescue on every eligible ticket. This is a
  /// convenience over tapping "Rescue" on each card in turn -- it sends the
  /// exact same ARM command once per ticket, nothing more, so the per-ticket
  /// guardrails (G1-G12 in RescueHedge.mqh) apply to each exactly as they
  /// would one at a time.
  Future<void> _confirmHedgeAll(BuildContext context) async {
    final n = eligiblePositions.length;
    final totalLoss = eligiblePositions.fold<double>(
      0,
      (sum, p) => sum + p.floatingPnl + p.swap + p.commission,
    );
    final lossColor = context.tokens.negative;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final theme = Theme.of(dialogContext);
        return AlertDialog(
          title: Text('Start $n rescue hedge${n == 1 ? '' : 's'}?'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Combined loss now', style: theme.textTheme.labelSmall),
                Text(
                  totalLoss.toStringAsFixed(2),
                  style: theme.textTheme.titleLarge?.copyWith(color: lossColor),
                ),
                const Divider(height: 24),
                Text(
                  'Arms a SEPARATE rescue on each of these $n position${n == 1 ? '' : 's'}, '
                  'independently. Each one opens its own opposite-side hedge and works back '
                  'toward flat on its own -- this is the same Rescue action you\'d start from '
                  'each card, just fired for all of them in one tap.',
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: 8),
                Text(
                  'A hedge does not reduce a loss. It FREEZES it — and costs spread, a second '
                  'commission and swap per position, every time. It only improves if price '
                  'swings enough for the EA to bank profit repeatedly; in a one-way trend it '
                  'cannot work, and that cost is now paid on every position hedged here.',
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
                          'By default the EA auto-aborts a rescue once its combined loss '
                          'reaches -\$50, set by InpRescueMaxLossMoney -- adjustable in the '
                          'EA\'s inputs, or you can stop any of them manually at any time.',
                          style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text('Hedge all $n'),
            ),
          ],
        );
      },
    );
    if (confirmed == true) onHedgeAll(eligiblePositions.map((p) => p.ticket).toList());
  }
}

/// A card for a position the EA does not own.
///
/// Deliberately offers none of the controls a MANAGED position gets -- no
/// Close, no Modify SL/TP, no Scale In -- because the EA refuses all three
/// on a magic it does not own, and a button that silently fails is worse
/// than no button. The two it does offer both work on an unowned ticket:
/// Reduce, which the EA accepts on an adopted host, and Rescue, which is
/// what does the adopting.
class UnmanagedPositionCard extends StatelessWidget {
  const UnmanagedPositionCard({
    super.key,
    required this.position,
    required this.rescue,
    required this.profitCycle,
    required this.canHedge,
    required this.hedgeUnavailableReason,
    required this.showRescue,
    required this.showProfitCycle,
    required this.enabled,
    required this.onReduce,
    required this.onArmRescue,
    required this.onEndRescue,
    required this.onStartProfitCycle,
    required this.onStopProfitCycle,
  });

  final BasketPosition position;
  final RescueEntry? rescue;
  final ProfitCycleEntry? profitCycle;
  final bool canHedge;
  final String hedgeUnavailableReason;
  final bool showRescue;
  final bool showProfitCycle;
  final bool enabled;
  final void Function(int ticket, double percent) onReduce;
  /// [hedgeSlDistance] null means "let the EA pick", which is what arming
  /// did unconditionally before the dialog offered an override.
  final void Function(int ticket, double netTargetMoney, double? hedgeSlDistance, bool deleverage)
      onArmRescue;
  final void Function(int ticket, RescueMode mode) onEndRescue;
  final void Function(int ticket, String symbol) onStartProfitCycle;
  final void Function(int ticket) onStopProfitCycle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final net = position.floatingPnl + position.swap + position.commission;
    final positive = net >= 0;
    final direction = position.direction;
    final directionColor =
        direction == null ? theme.colorScheme.outline : direction == OrderSide.buy ? tokens.positive : tokens.negative;

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(left: BorderSide(color: directionColor, width: 4)),
        ),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      position.symbol,
                      style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                  Text(
                    '${positive ? '+' : ''}${net.toStringAsFixed(2)}',
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: tokens.pnl(net),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                [
                  if (direction != null) direction == OrderSide.buy ? 'BUY' : 'SELL',
                  if (position.volume != null) '${position.volume!.toStringAsFixed(2)} lots',
                  '#${position.ticket}',
                ].join(' · '),
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Icon(
                    position.isHandOpened ? Icons.back_hand_outlined : Icons.smart_toy_outlined,
                    size: 14,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      position.isHandOpened
                          ? 'Opened by hand — the EA will not act on it'
                          : 'Another EA owns this (magic ${position.magic ?? '?'})',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ),
                ],
              ),
              if (rescue != null) ...[
                const Divider(height: 20),
                RescuePanel(
                  rescue: rescue!,
                  enabled: enabled,
                  onEnd: (mode) => onEndRescue(position.ticket, mode),
                ),
              ] else if (profitCycle != null) ...[
                const Divider(height: 20),
                ProfitCyclePanel(
                  cycle: profitCycle!,
                  enabled: enabled,
                  onStop: () => _confirmStopProfitCycle(context),
                ),
              ] else ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: enabled ? () => _confirmReduce(context) : null,
                      icon: const Icon(Icons.content_cut, size: 16),
                      label: const Text('Reduce'),
                    ),
                    if (showRescue)
                      canHedge
                          ? OutlinedButton.icon(
                              onPressed: enabled ? () => _confirmRescue(context) : null,
                              icon: const Icon(Icons.shield_outlined, size: 16),
                              label: const Text('Rescue'),
                            )
                          // Disabled and RELABELLED rather than hidden, so
                          // the reason is visible where the action would
                          // have been rather than being silently absent.
                          : Tooltip(
                              message: hedgeUnavailableReason,
                              child: OutlinedButton.icon(
                                onPressed: null,
                                icon: const Icon(Icons.shield_outlined, size: 16),
                                label: const Text('Rescue N/A'),
                              ),
                            ),
                    // Same hedging gate as Rescue, and for the same reason:
                    // on a netting account an opposite-side scalp nets
                    // against the position being shaved instead of trading
                    // beside it, so the whole mechanism becomes something
                    // else. The EA re-checks and answers
                    // PROFIT_CYCLE_REJECTED regardless.
                    if (showProfitCycle)
                      canHedge
                          ? OutlinedButton.icon(
                              onPressed: enabled ? () => _confirmProfitCycle(context) : null,
                              icon: const Icon(Icons.autorenew, size: 16),
                              label: const Text('Profit Cycle'),
                            )
                          : Tooltip(
                              message: hedgeUnavailableReason,
                              child: OutlinedButton.icon(
                                onPressed: null,
                                icon: const Icon(Icons.autorenew, size: 16),
                                label: const Text('Profit Cycle N/A'),
                              ),
                            ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _confirmReduce(BuildContext context) async {
    final volume = position.volume;
    var percent = 50.0;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (builderContext, setDialogState) => AlertDialog(
          title: const Text('Reduce position?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Closes part of ${position.symbol} #${position.ticket} at market, '
                'right now. The rest keeps running.',
              ),
              const SizedBox(height: 16),
              Text('Close ${percent.round()}%', style: Theme.of(builderContext).textTheme.titleMedium),
              Slider(
                value: percent,
                min: 10,
                max: 100,
                divisions: 9,
                label: '${percent.round()}%',
                onChanged: (value) => setDialogState(() => percent = value),
              ),
              if (volume != null)
                Text(
                  'About ${(volume * percent / 100).toStringAsFixed(2)} of '
                  '${volume.toStringAsFixed(2)} lots, leaving '
                  '${(volume * (100 - percent) / 100).toStringAsFixed(2)}.',
                  style: Theme.of(builderContext).textTheme.bodySmall,
                ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Reduce')),
          ],
        ),
      ),
    );
    if (confirmed == true) onReduce(position.ticket, percent);
  }

  Future<void> _confirmProfitCycle(BuildContext context) async {
    final loss = position.floatingPnl + position.swap + position.commission;
    final config = clampProfitCycleConfig();
    final lossColor = context.tokens.negative;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final theme = Theme.of(dialogContext);
        return AlertDialog(
          title: const Text('Start a profit cycle?'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Loss now on #${position.ticket}', style: theme.textTheme.labelSmall),
                Text(
                  loss.toStringAsFixed(2),
                  style: theme.textTheme.titleLarge?.copyWith(color: lossColor),
                ),
                const Divider(height: 24),
                Text(
                  'The EA will run small scalps on ${position.symbol} and spend '
                  '${(config.reinvestmentRatio * 100).round()}% of each one it banks buying back '
                  'part of this position. The other ${(config.equityBufferRatio * 100).round()}% '
                  'is kept.',
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: 8),
                Text(
                  'Each buy-back REALIZES that slice of the loss — but the scalp pays for it, not '
                  'your equity. The position shrinks and its floating loss shrinks with it. '
                  'Unlike a hedge, this genuinely makes the loss smaller.',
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
                        // The honest half. A scalp that loses is real cash
                        // gone with no buy-back behind it, and the card's
                        // shaved-volume figure keeps climbing off the wins
                        // regardless -- so the trader is told before starting
                        // rather than left to work it out from the number.
                        child: Text(
                          'Scalps that LOSE subtract from this. If they do not earn, you have paid '
                          'spread to turn paper loss into booked loss. The card shows the net cash '
                          'effect beside the volume shaved — watch that one.\n\n'
                          'The EA stops the cycle on its own once the scalps have lost '
                          '${config.maxScalpLossMoney.toStringAsFixed(2)} overall, and you can stop '
                          'it by hand at any time.',
                          style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  'It only opens scalps while the market is ranging — the EA refuses new ones when '
                  'ADX says it is trending. It cannot start while a rescue hedge is running on this '
                  'position, and stopping it leaves the position at whatever size it has reached.',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Start cycle'),
            ),
          ],
        );
      },
    );
    if (confirmed == true) onStartProfitCycle(position.ticket, position.symbol);
  }

  Future<void> _confirmStopProfitCycle(BuildContext context) async {
    final cycle = profitCycle;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Stop the profit cycle?'),
        content: Text(
          'Closes the scalp legs this cycle has open. '
          '${position.symbol} #${position.ticket} stays open at '
          '${(cycle?.targetVolumeNow ?? position.volume ?? 0).toStringAsFixed(2)} lots — stopping '
          'here does not realize what is left of the loss.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Stop cycle')),
        ],
      ),
    );
    if (confirmed == true) onStopProfitCycle(position.ticket);
  }

  Future<void> _confirmRescue(BuildContext context) async {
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
                          'By default the EA auto-aborts and flattens this once the combined '
                          'loss reaches -\$50 (InpRescueMaxLossMoney) -- adjustable in the '
                          'EA\'s inputs. Either way, you can also stop it manually at any time.',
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
}
