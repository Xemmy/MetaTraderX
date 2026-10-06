import 'package:flutter/material.dart';

import '../../../core/models/basket_status.dart';
import '../../../core/models/ea_config.dart';
import '../../../core/models/execute_order.dart';
import '../../../core/models/modify_sl_tp.dart';
import '../../../core/models/profit_cycle.dart';
import '../../../core/models/profit_cycle_ended.dart';
import '../../../core/models/rescue_ended.dart';
import '../../../core/models/rescue_hedge.dart';
import '../../../core/models/rescue_status.dart';
import '../../../core/models/symbol_info.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/format_money.dart';
import '../../../core/utils/profit_cycle_calculator.dart';
import '../../activity/screens/tradingview_chart_screen.dart';
import '../../dashboard/widgets/feature_info_icon.dart';
import 'position_card.dart';
import 'position_group_card.dart' show InfoChip;
import 'profit_cycle_panel.dart';
import 'rescue_arm_dialog.dart';
import 'rescue_panel.dart';
import 'sheets/edit_sheet_row.dart';
import 'sheets/modify_sl_tp_sheet.dart';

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

/// One slim line standing in for every hand-opened position on one symbol
/// and side: count, total lots, volume-weighted average entry and net P/L.
/// Tapping it shows (or hides) the individual [UnmanagedPositionCard]s,
/// which the Positions tab lists right under it.
class UnmanagedBucketHeader extends StatelessWidget {
  const UnmanagedBucketHeader({
    super.key,
    required this.positions,
    required this.expanded,
    required this.onTap,
    this.currency,
    this.hedgedCount = 0,
  });

  final List<BasketPosition> positions;
  final bool expanded;
  final VoidCallback onTap;
  final String? currency;
  final int hedgedCount;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final first = positions.first;
    final direction = first.direction;
    final sideColor = direction == OrderSide.buy
        ? tokens.positive
        : direction == OrderSide.sell
            ? tokens.negative
            : tokens.textSecondary;
    final sideLabel = direction == OrderSide.buy
        ? 'BUY'
        : direction == OrderSide.sell
            ? 'SELL'
            : '?';

    var lots = 0.0;
    var weighted = 0.0;
    var weightedLots = 0.0;
    var net = 0.0;
    for (final p in positions) {
      net += p.floatingPnl + p.swap + p.commission;
      final v = p.volume;
      if (v == null) continue;
      lots += v;
      final open = p.openPrice;
      if (open != null) {
        weighted += open * v;
        weightedLots += v;
      }
    }
    final avg = weightedLots > 0 ? weighted / weightedLots : null;
    final avgText = avg?.toStringAsFixed(avg >= 50 ? 2 : 5);

    final secondary = theme.textTheme.bodySmall?.copyWith(
      color: tokens.textSecondary,
      fontSize: 11,
    );

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 3),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(
            border: Border(left: BorderSide(color: sideColor, width: 3)),
          ),
          padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '${first.symbol} $sideLabel · ${lots.toStringAsFixed(2)} lots',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      [
                        '${positions.length} positions',
                        if (avgText != null) 'avg $avgText',
                        if (hedgedCount > 0) 'hedged $hedgedCount',
                      ].join(' · '),
                      style: secondary,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 120),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Text(
                    '${net > 0 ? '+' : ''}${formatMoney(net, currency)}',
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: tokens.pnl(net),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              Icon(
                expanded ? Icons.expand_less : Icons.expand_more,
                color: tokens.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A card for a position the EA did not open.
///
/// Which controls it offers follows the EA's Basket Command Scope, not the
/// position's provenance. [commandable] says whether a basket command will
/// actually reach this ticket right now:
///
///  - false (the default scope): Close and Modify SL/TP are omitted, because
///    the EA refuses both on a magic outside its scope and a button that
///    silently fails is worse than no button. Reduce and Rescue still appear --
///    both work on an unowned ticket, the first because the EA accepts it on an
///    adopted host, the second because it is what does the adopting.
///  - true: Close and Modify SL/TP appear too, so a hand-opened trade the
///    trader has deliberately brought into the basket gets the same controls as
///    an EA-owned one. Offering them while the EA would refuse is exactly the
///    silent-failure this card was built to avoid, which is why they are gated
///    rather than always shown.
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
    this.commandable = false,
    this.showPipsFields = true,
    this.onClose,
    this.onModify,
    this.eaRescueConfig,
    this.lastRescueRejection,
    this.lastRescueEnded,
    this.lastProfitCycleRejection,
    this.lastProfitCycleEnded,
    this.symbolInfo,
    this.currency,
    this.onNewTranche,
    this.onOpenCloseAtProfit,
    this.onOpenLockSlBe,
    this.manualRiskGroup,
    this.manualTpGroup,
    this.netExposure,
  });

  final BasketPosition position;

  /// The Manual Risk Guard group this hand-opened position belongs to, or
  /// null when the guard is off or not covering it. Drives the small chip
  /// saying whose stop this is -- see [manualRiskChipLabel].
  final ManualRiskGroupStatus? manualRiskGroup;

  /// The Manual TP Guard group this hand-opened position belongs to, or null
  /// when that guard is off -- see [manualTpChipLabel].
  final ManualTpGroupStatus? manualTpGroup;

  /// This symbol's net exposure across every open position, or null when the
  /// EA hasn't reported one. Drives the account wipe-out chip -- see
  /// [accountWipeoutChipLabel].
  final SymbolNetExposure? netExposure;

  /// Whether the EA's current Basket Command Scope covers this ticket.
  final bool commandable;

  /// Mirrors the Pips Fields setting the managed cards honour, so the SL/TP
  /// sheet offered here behaves identically to the one they open.
  final bool showPipsFields;

  /// Close / re-stop this one ticket. Both are only ever invoked while
  /// [commandable] is true; null leaves the buttons out entirely.
  final void Function(int ticket)? onClose;
  final void Function(ModifySlTpPayload payload)? onModify;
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

  /// The EA's live Rescue Hedge tuning, or null until it has reported one.
  /// Feeds the hedges-opened ceiling in [RescuePanel] and the abort limit
  /// stated in [showRescueArmDialog] -- both must read the number the EA is
  /// actually running rather than a value invented app-side.
  final EaRescueConfigValues? eaRescueConfig;

  /// The most recent rescue/profit-cycle refusal on THIS account, rendered
  /// only when its ticket matches [position]. Both were previously parsed
  /// into state and never read by any widget -- see
  /// docs/PROFIT_CYCLE_ZONE_RESCUE_USABILITY_PLAN.md Part 4a.
  final RescueRejectedPayload? lastRescueRejection;
  final ProfitCycleRejectedPayload? lastProfitCycleRejection;

  /// The most recent rescue/Profit Cycle that ENDED on this account, shown
  /// only once its ticket matches AND no active rescue/cycle is running here
  /// -- the entity already left [rescue]/[profitCycle] by absence, so this
  /// is the only way the card explains why it reverted to buttons.
  final RescueEndedPayload? lastRescueEnded;
  final ProfitCycleEndedPayload? lastProfitCycleEnded;

  /// Tick meta for [position.symbol], passed straight through to
  /// [PositionCard] for its SL/TP $ figures.
  final SymbolInfo? symbolInfo;
  final String? currency;

  /// Opens a Scale In sheet pre-filled for this position's symbol/side --
  /// same flow [PositionGroupCard] offers on a managed grid, wired here so a
  /// hand-opened trade in scope gets the same "New Tranche" affordance.
  final VoidCallback? onNewTranche;
  final VoidCallback? onOpenCloseAtProfit;
  final VoidCallback? onOpenLockSlBe;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final net = position.floatingPnl + position.swap + position.commission;
    final direction = position.direction;
    final directionColor =
        direction == null ? theme.colorScheme.outline : direction == OrderSide.buy ? tokens.positive : tokens.negative;
    // Only ever the most recent refusal on the whole account, so it is only
    // shown here once its ticket actually matches -- otherwise a rejection
    // on some other position would appear to be about this one.
    final rescueRejectionReason =
        lastRescueRejection?.ticket == position.ticket ? lastRescueRejection!.reason : null;
    final profitCycleRejectionReason =
        lastProfitCycleRejection?.ticket == position.ticket ? lastProfitCycleRejection!.reason : null;
    // Only shown once no rescue/cycle is actually running here (below) --
    // otherwise a rescue ARMED again right after would show its live panel
    // AND a stale "ended" banner for the one before it.
    final rescueEnded =
        lastRescueEnded?.hostTicket == position.ticket ? lastRescueEnded : null;
    final profitCycleEnded =
        lastProfitCycleEnded?.targetTicket == position.ticket ? lastProfitCycleEnded : null;

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 3),
      clipBehavior: Clip.antiAlias,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(left: BorderSide(color: directionColor, width: 3)),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              PositionCard(
                position: position,
                pnl: net,
                symbolInfo: symbolInfo,
                currency: currency,
                infoChips: [
                  InfoChip(label: 'Floating ${position.floatingPnl.toStringAsFixed(2)}'),
                  InfoChip(label: 'Net ${net.toStringAsFixed(2)}'),
                  if (position.magic != null) InfoChip(label: 'Magic ${position.magic}'),
                  if (manualRiskChipLabel(position, manualRiskGroup) case final label?) InfoChip(label: label),
                  if (manualTpChipLabel(position, manualTpGroup) case final label?) InfoChip(label: label),
                  if (virtualLevelsChipLabel(position) case final label?) InfoChip(label: label),
                  if (accountWipeoutChipLabel(position, netExposure, digits: symbolInfo?.digits) case final label?)
                    InfoChip(label: label),
                ],
                onOpenChart: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => TradingViewChartScreen(symbol: position.symbol)),
                ),
                onCloseAtProfit: commandable ? onOpenCloseAtProfit : null,
                closeAtProfitDisabledReason: !commandable
                    ? 'Out of Basket Command Scope'
                    : onOpenCloseAtProfit == null
                    ? 'Not available right now'
                    : null,
                onLockSlBe: commandable ? onOpenLockSlBe : null,
                lockSlBeDisabledReason: !commandable
                    ? 'Out of Basket Command Scope'
                    : onOpenLockSlBe == null
                    ? 'Not available right now'
                    : null,
                onAdvanced: commandable && onModify != null ? () => _showEditSheet(context) : null,
                advancedDisabledReason: !commandable ? 'Out of Basket Command Scope' : null,
                // Unlike the other three buttons, New Tranche submits a brand
                // new EA order rather than touching this hand-opened
                // position, so it is never gated on Basket Command Scope.
                onNewTranche: onNewTranche,
                newTrancheDisabledReason: onNewTranche == null ? 'Not available right now' : null,
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  Icon(
                    position.isHandOpened ? Icons.back_hand_outlined : Icons.smart_toy_outlined,
                    size: 12,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      position.isHandOpened
                          ? (commandable ? 'Opened by hand · in basket scope' : 'Opened by hand · out of basket scope')
                          : 'Another EA owns this (magic ${position.magic ?? '?'})${commandable ? ' · in scope' : ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontStyle: FontStyle.italic,
                        fontSize: 11,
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
                  maxHedgesCeiling: eaRescueConfig?.maxHedgesCeiling,
                ),
              ] else if (profitCycle != null) ...[
                const Divider(height: 20),
                ProfitCyclePanel(
                  cycle: profitCycle!,
                  enabled: enabled,
                  onStop: () => _confirmStopProfitCycle(context),
                ),
              ] else ...[
                const SizedBox(height: 6),
                // The highest-value fix in the usability pass: this data was
                // parsed into state and thrown away by every widget until
                // now. Rendered verbatim -- these are free-text reasons the
                // EA authors already wrote for traders.
                if (rescueRejectionReason != null || profitCycleRejectionReason != null) ...[
                  RejectionBanner(reason: rescueRejectionReason ?? profitCycleRejectionReason!),
                  const SizedBox(height: 8),
                ] else if (rescueEnded != null || profitCycleEnded != null) ...[
                  if (rescueEnded != null)
                    EndedBanner(
                      message: 'Rescue ${rescueEnded.succeeded ? 'completed' : 'ended'}: ${rescueEnded.endReason.label}',
                      succeeded: rescueEnded.succeeded,
                    )
                  else
                    EndedBanner(
                      message:
                          'Profit cycle ${profitCycleEnded!.succeeded ? 'completed' : 'ended'}: ${profitCycleEnded.endReason.label}',
                      succeeded: profitCycleEnded.succeeded,
                    ),
                  const SizedBox(height: 8),
                ],
                OutlinedButtonTheme(
                  data: OutlinedButtonThemeData(
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      minimumSize: const Size(0, 32),
                      textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                    ),
                  ),
                  child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    OutlinedButton.icon(
                      onPressed: enabled ? () => _confirmReduce(context) : null,
                      icon: const Icon(Icons.content_cut, size: 16),
                      label: const Text('Reduce'),
                    ),
                    // Only while the scope actually covers this ticket -- see
                    // the class comment on why these are gated rather than
                    // always rendered.
                    if (commandable && onModify != null)
                      OutlinedButton.icon(
                        onPressed: enabled ? () => _showEditSheet(context) : null,
                        icon: const Icon(Icons.edit_outlined, size: 16),
                        label: Text(position.sl == null ? 'Set SL/TP' : 'Modify SL/TP'),
                      ),
                    if (commandable && onClose != null)
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(foregroundColor: tokens.negative),
                        onPressed: enabled ? () => _confirmClose(context) : null,
                        icon: const Icon(Icons.close, size: 16),
                        label: const Text('Close'),
                      ),
                    if (showRescue)
                      canHedge
                          ? OutlinedButton.icon(
                              onPressed: enabled
                                  ? () => showRescueArmDialog(
                                        context,
                                        position: position,
                                        onArmRescue: onArmRescue,
                                        maxLossMoney: eaRescueConfig?.maxLossMoney,
                                      )
                                  : null,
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
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _confirmClose(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Close position?'),
        content: Text(
          position.isHandOpened
              ? 'Force-closes #${position.ticket} on ${position.symbol} at market. You opened this '
                  'trade by hand — the EA can close it because you brought hand-opened trades into '
                  'the basket scope.'
              : 'Force-closes #${position.ticket} on ${position.symbol} at market. Another EA opened '
                  'this trade and may react to it disappearing.',
          style: Theme.of(dialogContext).textTheme.bodySmall,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: dialogContext.tokens.negative),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Close'),
          ),
        ],
      ),
    );
    if (confirmed == true) onClose?.call(position.ticket);
  }

  Future<void> _showEditSheet(BuildContext context) async {
    final result = await showModalBottomSheet<ModifySlTpResult>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => ModifySlTpSheet(
        title: '${position.symbol} · ${position.isHandOpened ? 'Manual' : 'Foreign EA'} · '
            '#${position.ticket}',
        // No applyToAll: it batches across the ticket's symbol, and sweeping
        // every trade on a symbol off the back of a hand-opened one is a
        // bigger action than this card should offer without saying so.
        initialSl: position.sl,
        initialTp: position.tp,
        showPipsFields: showPipsFields,
        infoRows: [
          EditSheetRow(label: 'Floating P/L', value: position.floatingPnl.toStringAsFixed(2)),
          EditSheetRow(label: 'Swap', value: position.swap.toStringAsFixed(2)),
          EditSheetRow(label: 'Commission', value: position.commission.toStringAsFixed(2)),
        ],
      ),
    );
    if (result == null) return;
    onModify?.call(
      ModifySlTpPayload(
        ticket: position.ticket,
        mode: result.mode,
        sl: result.wireSl,
        tp: result.wireTp,
        slMoney: result.slMoney,
        tpMoney: result.tpMoney,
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
                          // Never a figure here: this app only learns the EA's
                          // real scalp-loss abort limit after the cycle has
                          // started and reports it, and a plausible-looking
                          // number that turns out wrong is worse than none.
                          'The EA stops the cycle on its own once the scalps have lost the EA\'s '
                          'default amount overall — this app will not know that figure until the '
                          'cycle has actually started and reports it. You can also stop it by hand '
                          'at any time.',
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
}

/// The chip a hand-opened position shows under the Manual Risk Guard, or null
/// when the guard isn't covering it. Says whose stop is in force: the
/// guard's shared group stop, or a tighter one the trader set themselves
/// (which the guard keeps).
String? manualRiskChipLabel(BasketPosition position, ManualRiskGroupStatus? group) {
  if (group == null || !position.isHandOpened) return null;
  if (group.state == ManualRiskGroupState.overBudget) return 'Risk guard: over budget';
  if (group.state == ManualRiskGroupState.error) return 'Risk guard: SL not set';
  final sl = position.sl;
  if (sl == null || group.sl <= 0) return 'Risk guard: setting SL';
  // Half a smallest-price-step of tolerance, the same idea as the EA's
  // half-tick comparison; prices here are at most 5 decimals.
  if ((sl - group.sl).abs() < 0.000005) return 'SL by risk guard';
  return 'Your SL kept (risk guard)';
}

/// The chip a hand-opened position shows under the Manual TP Guard, or null
/// when the guard isn't covering it. Says whose TP is in force: the guard's
/// shared group TP, or one the trader set (which the guard always keeps).
String? manualTpChipLabel(BasketPosition position, ManualTpGroupStatus? group) {
  if (group == null || !position.isHandOpened) return null;
  final tp = position.tp;
  final hasTp = tp != null && tp > 0;
  // Half a smallest-price-step of tolerance, same as [manualRiskChipLabel].
  if (hasTp && group.tp > 0 && (tp - group.tp).abs() < 0.000005) return 'TP by TP guard';
  if (group.state == ManualTpGroupState.pending) return 'TP guard: setting TP';
  if (hasTp) return 'Your TP kept (TP guard)';
  if (group.state == ManualTpGroupState.beyondPrice) return 'TP guard: past target';
  if (group.state == ManualTpGroupState.error) return 'TP guard: TP not set';
  return 'TP guard: setting TP';
}

/// The chip a position shows while the EA holds its SL and/or TP itself
/// (mt5_ea/VirtualSlTp.mqh) rather than the broker: nothing is on the MT5
/// chart, and the level is enforced only while the EA is running. Null when
/// both levels are broker-side (or unset).
String? virtualLevelsChipLabel(BasketPosition position) {
  if (position.slVirtual && position.tpVirtual) return 'Virtual SL + TP';
  if (position.slVirtual) return 'Virtual SL';
  if (position.tpVirtual) return 'Virtual TP';
  return null;
}

/// The "max SL before the whole account is at risk" chip: the price at which
/// this symbol alone moving would take equity to zero
/// ([SymbolNetExposure.accountWipeoutPrice], net of every position on the
/// symbol). Null when the EA didn't report one, or when [position] is on the
/// opposite side of the symbol's net exposure -- for it that price is in its
/// profit direction, so it is no stop at all.
String? accountWipeoutChipLabel(BasketPosition position, SymbolNetExposure? exposure, {int? digits}) {
  final price = exposure?.accountWipeoutPrice;
  final side = position.direction;
  if (exposure == null || price == null || side == null) return null;
  final sameSide = switch (exposure.netSide) {
    NetExposureSide.buy => side == OrderSide.buy,
    NetExposureSide.sell => side == OrderSide.sell,
    NetExposureSide.flat => false,
  };
  if (!sameSide) return null;
  return 'Account wipe-out SL ≈ ${price.toStringAsFixed(digits ?? 5)}';
}
