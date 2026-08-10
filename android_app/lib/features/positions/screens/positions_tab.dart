import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/alert_rule.dart';
import '../../../core/models/basket_status.dart';
import '../../../core/models/execute_order.dart';
import '../../../core/models/modify_grid.dart';
import '../../../core/models/modify_sl_tp.dart';
import '../../../core/models/profit_cycle.dart';
import '../../../core/models/rescue_hedge.dart';
import '../../../core/models/rescue_status.dart';
import '../../../core/models/reset_zone.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/settings/feature_flags_providers.dart';
import '../../../core/utils/grid_calculator.dart';
import '../../../core/utils/grid_modify_calculator.dart';
import '../../../core/utils/position_average_calculator.dart';
import '../../../core/utils/price_format.dart';
import '../../../core/utils/profit_cycle_calculator.dart';
import '../../../widgets/risk_preview_widget.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../../dashboard/state/dashboard_notifier.dart';
import '../../dashboard/state/dashboard_state.dart';
import '../../dashboard/widgets/emergency_actions_panel.dart';
import '../../dashboard/widgets/emergency_panel.dart';
import '../widgets/pair_averages_section.dart';
import '../../dashboard/widgets/feature_info_icon.dart';
import '../widgets/blocked_action_card.dart';
import '../../activity/widgets/alerts_panel.dart';

/// Positions tab (CLAUDE.md Phase 1): a red, collapsed-by-default
/// [EmergencyPanel] for the most destructive actions (Close All/Nuke
/// All/Reverse All/Panic Break-Even) pinned at the top, a foldable blue
/// "Basket Control" panel for routine basket-wide tools underneath it, then
/// a compact, color-coded, expandable list subscribed to the WSS trade
/// state stream (via [dashboardProvider]'s BASKET_STATUS-derived state),
/// grouped by orderId so each pair expands to show Tranche A/B/C with
/// individual floating P&L. Swipe left to close a leg, swipe right to
/// inspect/edit it.
/// Opens the shared SL/TP sheet scoped to one SIDE of one symbol, and sends
/// it as an `applyToAll` batch narrowed by `direction`.
///
/// On a hedging account a pair can hold buys and sells at once, and they need
/// opposite stops -- one absolute price cannot be valid for both, since a
/// level that protects a long is already breached for a short. Before the
/// `direction` field existed, "set a stop on my XAUUSD" could only mean every
/// position on the symbol, which is wrong whenever both sides are open.
///
/// `applyToAll` needs a ticket to establish which symbol it means, so this
/// passes the first leg on that side as the representative. Which one it is
/// does not matter -- the EA re-derives the batch from the ticket's symbol
/// and then filters by side.
Future<void> _editSideSlTp(
  BuildContext context,
  WidgetRef ref,
  List<BasketPosition> positions,
  String symbol,
  OrderSide side,
) async {
  final legs = positions.where((p) => p.symbol == symbol && p.direction == side).toList();
  if (legs.isEmpty) return;
  final sideLabel = side == OrderSide.buy ? 'BUY' : 'SELL';

  final result = await showModalBottomSheet<_ModifySlTpResult>(
    context: context,
    isScrollControlled: true,
    builder: (sheetContext) => Consumer(
      builder: (_, innerRef, __) => _ModifySlTpSheet(
        title: '$symbol · $sideLabel · ${legs.length} position${legs.length == 1 ? '' : 's'}',
        subtitle: 'Applies to every $sideLabel on $symbol, leaving the other side alone.',
        showPipsFields: innerRef.watch(featureFlagsProvider).showPipsFields,
        infoRows: [
          _EditSheetRow(
            label: 'Average entry',
            value: formatQuoteDistance(weightedAverageEntry(legs) ?? 0),
          ),
          _EditSheetRow(
            label: 'Total volume',
            value: legs.fold<double>(0, (sum, p) => sum + (p.volume ?? 0)).toStringAsFixed(2),
          ),
        ],
      ),
    ),
  );
  if (result == null) return;

  ref.read(dashboardProvider.notifier).modifySlTp(
        ModifySlTpPayload(
          ticket: legs.first.ticket,
          applyToAll: true,
          direction: side,
          mode: result.mode,
          sl: result.sl,
          tp: result.tp,
        ),
      );
}

class PositionsTab extends ConsumerWidget {
  const PositionsTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(dashboardProvider);
    final notifier = ref.read(dashboardProvider.notifier);
    final flags = ref.watch(featureFlagsProvider);
    final positions = state.basketStatus?.positions ?? const <BasketPosition>[];
    final pendingOrders = state.basketStatus?.pendingOrders ?? const <PendingOrder>[];
    final connected = state.connectionStatus == WebSocketConnectionStatus.connected;

    // Positions and resting orders are grouped together under the same key,
    // so one grid is one card showing its complete state. That matters most
    // for a grid that has filled nothing yet: it has no positions at all,
    // and grouping only over `positions` (as this did before pending orders
    // were reported) left it invisible.
    //
    // Unmanaged (hand-opened / foreign-EA) positions are split out BEFORE
    // grouping rather than keyed alongside. They report `orderId: ""`, so
    // the empty-orderId fallback below would key them by symbol and merge
    // them into whichever managed card shares that symbol -- putting
    // positions the EA cannot touch behind controls that would silently
    // refuse them. They get their own section instead.
    final managedPositions = positions.where((p) => p.isManaged).toList();
    final unmanagedPositions = positions.where((p) => !p.isManaged).toList();

    final grouped = <String, List<BasketPosition>>{};
    for (final position in managedPositions) {
      grouped.putIfAbsent(position.orderId.isEmpty ? position.symbol : position.orderId, () => []).add(position);
    }
    final pendingGrouped = <String, List<PendingOrder>>{};
    for (final order in pendingOrders) {
      pendingGrouped.putIfAbsent(order.orderId.isEmpty ? order.symbol : order.orderId, () => []).add(order);
    }
    // Position groups first, in their existing order, then any group that
    // exists purely as resting orders.
    final groupKeys = <String>[
      ...grouped.keys,
      ...pendingGrouped.keys.where((key) => !grouped.containsKey(key)),
    ];

    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          // Pending & Blocked: parked grids and refused commands. Deliberately
          // first -- a dormant grid has no positions and no pending orders, so
          // it appears nowhere in the groups below and would otherwise be
          // completely invisible.
          for (final pending in state.pendingDeploys.values)
            BlockedActionCard.forPending(
              pending: pending,
              onDismiss: () => notifier.dismissPendingDeploy(pending.deployId),
              onTradeAnyway: connected ? () => notifier.activateDormantGrid(pending.deployId) : null,
            ),
          for (final blocked in state.blockedActions)
            BlockedActionCard.forBlocked(
              blocked: blocked,
              onDismiss: () => notifier.dismissBlockedAction(blocked),
              onTradeAnyway: connected ? () => notifier.retryWithOverride(blocked) : null,
            ),
          if (flags.showEmergencyNukeButtons) ...[
            EmergencyPanel(
              connected: connected,
              lockoutActive: state.emergencyHalt != null,
              onCloseAll: notifier.closeAllPositions,
              onNukeAll: notifier.nukeAll,
              onReverseAll: notifier.reverseAllPositions,
              onPanicBreakeven: notifier.panicBreakeven,
              onResetSafetyLockout: notifier.resetSafetyLockout,
            ),
            const SizedBox(height: 10),
            _ColorAccentExpansionPanel(
              accent: Colors.blue,
              icon: Icons.tune,
              title: 'Basket Control',
              subtitle: 'Cancel Pendings · Scale Out · Modify SL/TP · standing rules',
              child: EmergencyActionsPanel(
                connected: connected,
                basketTargetEnabled: state.basketTargetEnabled,
                basketTargetMoney: state.basketTargetMoney,
                basketEquityTrailEnabled: state.basketEquityTrailEnabled,
                basketEquityTrailMoney: state.basketEquityTrailMoney,
                timeExitEnabled: state.timeExitEnabled,
                timeExitMaxMinutes: state.timeExitMaxMinutes,
                onCancelPendings: notifier.cancelPendings,
                onScaleOut: notifier.scaleOut,
                onSetBasketTarget: (enabled, targetMoney) =>
                    notifier.setBasketTarget(enabled: enabled, targetMoney: targetMoney),
                onSetBasketEquityTrail: (enabled, trailMoney) =>
                    notifier.setBasketEquityTrail(enabled: enabled, trailMoney: trailMoney),
                onSetTimeExitRule: (enabled, maxMinutesOpen) =>
                    notifier.setTimeExitRule(enabled: enabled, maxMinutesOpen: maxMinutesOpen),
                onModifyAccountSlTp: (mode, sl, tp) =>
                    notifier.modifySlTp(ModifySlTpPayload(mode: mode, sl: sl, tp: tp)),
              ),
            ),
            const SizedBox(height: 16),
          ],
          // What each pair actually cost, across every fill. Sits above the
          // per-deploy cards deliberately: a trader thinks in pairs, while
          // the cards below are keyed by grid deploy, so two grids on XAUUSD
          // would otherwise never show one XAUUSD average.
          if (managedPositions.isNotEmpty) ...[
            PairAveragesSection(
              positions: managedPositions,
              title: 'Average entry per pair',
              enabled: connected,
              onModifySide: (symbol, side) =>
                  _editSideSlTp(context, ref, managedPositions, symbol, side),
              onSetSymbolBreakevenClose: (symbol, armed) =>
                  notifier.setSymbolBreakevenClose(symbol: symbol, enabled: armed),
              symbolBreakevenCloseStatus: (symbol) =>
                  state.basketStatus?.symbolBreakevenCloseFor(symbol),
              onQuickAddAlert: flags.showAlerts
                  ? (side) => showAddAlertSheet(
                        context,
                        ref,
                        initialSymbol: side.symbol,
                        initialKind: AlertRuleKind.pnlThreshold,
                      )
                  : null,
            ),
            const SizedBox(height: 10),
          ],
          if (unmanagedPositions.isNotEmpty) ...[
            // Kept separate rather than pooled with the managed ones: every EA
            // write path refuses these, so they get no SL/TP control, and
            // totalFloatingPnl excludes them everywhere else too.
            PairAveragesSection(
              positions: unmanagedPositions,
              title: 'Average entry per pair — hand-opened',
              enabled: connected,
              onQuickAddAlert: flags.showAlerts
                  ? (side) => showAddAlertSheet(
                        context,
                        ref,
                        initialSymbol: side.symbol,
                        initialKind: AlertRuleKind.pnlThreshold,
                      )
                  : null,
            ),
            const SizedBox(height: 10),
          ],
          if (positions.isEmpty && pendingOrders.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: Center(child: Text('No open positions or pending orders.')),
            )
          else
            for (final key in groupKeys)
              _PositionGroupCard(
                groupKey: key,
                positions: grouped[key] ?? const [],
                pendingOrders: pendingGrouped[key] ?? const [],
                onClose: notifier.closePosition,
                onModify: notifier.modifySlTp,
                runnerIsolationArmed: state.runnerIsolationOrderIds.contains(key),
                onSetRunnerIsolation: (orderId, enabled) =>
                    notifier.setRunnerIsolation(orderId: orderId, enabled: enabled),
                letItRunArmed: state.letItRunOrderIds.contains(key),
                onSetLetItRun: (orderId, letItRun) =>
                    notifier.setGridRunMode(orderId: orderId, letItRun: letItRun, trailingStop: letItRun),
                onScaleIn: (symbol, side, volume, stopLoss) => notifier.submitOrder(
                  symbol: symbol,
                  side: side,
                  volume: volume,
                  stopLoss: stopLoss,
                  comment: 'scale-in',
                ),
                onResetZone: (orderId) => notifier.resetZone(ResetZonePayload(orderId: orderId)),
                onModifyGrid: notifier.modifyGrid,
              ),
          if (unmanagedPositions.isNotEmpty) ...[
            const SizedBox(height: 8),
            _UnmanagedSectionHeader(
              count: unmanagedPositions.length,
              truncated: state.basketStatus?.unmanagedTruncated ?? false,
              eligiblePositions: unmanagedPositions
                  .where((p) => p.isHandOpened && state.rescueForTicket(p.ticket) == null)
                  .toList(),
              canHedge: state.canHedge,
              hedgeUnavailableReason: _hedgeUnavailableReason(state.marginMode),
              showRescue: flags.showRescueHedge,
              enabled: connected,
              onHedgeAll: (tickets) => notifier.armAllRescues(tickets: tickets),
            ),
            for (final position in unmanagedPositions)
              _UnmanagedPositionCard(
                position: position,
                rescue: state.rescueForTicket(position.ticket),
                profitCycle: state.profitCycleForTicket(position.ticket),
                canHedge: state.canHedge,
                hedgeUnavailableReason: _hedgeUnavailableReason(state.marginMode),
                showRescue: flags.showRescueHedge,
                showProfitCycle: flags.showProfitCycle,
                enabled: connected,
                onReduce: (ticket, percent) => notifier.reducePosition(ticket: ticket, percent: percent),
                onArmRescue: (ticket, target, hedgeSl, deleverage) => notifier.armRescue(
                  ticket: ticket,
                  netTargetMoney: target,
                  hedgeSlDistance: hedgeSl,
                  // Only ever sent as an explicit true: leaving it null on
                  // the "off" path means the EA applies its own configured
                  // default, which is how every other omitted field behaves.
                  deleverage: deleverage ? true : null,
                ),
                onEndRescue: (ticket, mode) => notifier.endRescue(ticket: ticket, mode: mode),
                onStartProfitCycle: (ticket, symbol) =>
                    notifier.startProfitCycle(ticket: ticket, symbol: symbol),
                onStopProfitCycle: (ticket) => notifier.stopProfitCycle(ticket: ticket),
              ),
          ],
        ],
      ),
    );
  }
}

/// Heading for the not-EA-managed positions section, plus the bulk "Hedge
/// All" action for arming a rescue on every eligible position at once.
class _UnmanagedSectionHeader extends StatelessWidget {
  const _UnmanagedSectionHeader({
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
                  style: theme.textTheme.titleLarge?.copyWith(color: Colors.red.shade600),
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

/// Why hedging is unavailable on this account, or null when it is fine.
String _hedgeUnavailableReason(String? marginMode) {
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

/// A card for a position the EA does not own.
///
/// Deliberately offers none of the controls a MANAGED position gets -- no
/// Close, no Modify SL/TP, no Scale In -- because the EA refuses all three
/// on a magic it does not own, and a button that silently fails is worse
/// than no button. The two it does offer both work on an unowned ticket:
/// Reduce, which the EA accepts on an adopted host, and Rescue, which is
/// what does the adopting.
class _UnmanagedPositionCard extends StatelessWidget {
  const _UnmanagedPositionCard({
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
    final net = position.floatingPnl + position.swap + position.commission;
    final positive = net >= 0;
    final direction = position.direction;
    final directionColor = direction == null
        ? theme.colorScheme.outline
        : direction == OrderSide.buy
            ? Colors.green.shade600
            : Colors.red.shade600;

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
                      color: positive ? Colors.green.shade600 : Colors.red.shade600,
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
                _RescuePanel(
                  rescue: rescue!,
                  enabled: enabled,
                  onEnd: (mode) => onEndRescue(position.ticket, mode),
                ),
              ] else if (profitCycle != null) ...[
                const Divider(height: 20),
                _ProfitCyclePanel(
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
                  style: theme.textTheme.titleLarge?.copyWith(color: Colors.red.shade600),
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
                          style: theme.textTheme.titleLarge?.copyWith(color: Colors.red.shade600),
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


/// Live state of a running rescue, plus the only stop it has.
/// Live state of a running Profit Cycle, plus the only stop it has.
///
/// The layout is deliberate. Net cash effect comes FIRST and carries the
/// colour; shaved volume sits under it as supporting detail. Shaved volume
/// alone reads as progress even while the account goes backwards -- a cycle
/// whose scalps lose money still accumulates it from the wins -- so the
/// number that says whether it was earned leads.
class _ProfitCyclePanel extends StatelessWidget {
  const _ProfitCyclePanel({required this.cycle, required this.enabled, required this.onStop});

  final ProfitCycleEntry cycle;
  final bool enabled;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final progress = cycle.progress;
    final underwater = cycle.isUnderwater;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.autorenew, size: 16, color: Colors.amber.shade700),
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
        const SizedBox(height: 10),

        // The headline number.
        Text('Net so far', style: theme.textTheme.labelSmall),
        Text(
          cycle.netCashEffect.toStringAsFixed(2),
          style: theme.textTheme.titleLarge?.copyWith(
            color: underwater ? Colors.red.shade600 : Colors.green.shade700,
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
              valueColor: AlwaysStoppedAnimation(underwater ? Colors.amber.shade700 : Colors.green.shade600),
            ),
          ),
        ],

        const SizedBox(height: 10),
        Wrap(
          spacing: 12,
          runSpacing: 4,
          children: [
            _InfoChip(label: 'Scalps ${cycle.scalpsWon}W / ${cycle.scalpsLost}L'),
            _InfoChip(label: 'Scalp P&L ${cycle.scalpPnl.toStringAsFixed(2)}'),
            _InfoChip(label: 'Kept ${cycle.equityBuffer.toStringAsFixed(2)}'),
            if (cycle.creditBuffer > 0)
              _InfoChip(label: 'Waiting ${cycle.creditBuffer.toStringAsFixed(2)}'),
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
            color: cycle.hasAutomaticAbort ? theme.colorScheme.outline : Colors.red.shade600,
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

class _RescuePanel extends StatelessWidget {
  const _RescuePanel({required this.rescue, required this.enabled, required this.onEnd});

  final RescueEntry rescue;
  final bool enabled;
  final void Function(RescueMode mode) onEnd;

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
          '${rescue.hedgesOpened} hedge(s) opened',
          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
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
            color: rescue.remaining > 0 ? theme.colorScheme.onSurfaceVariant : Colors.green.shade600,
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

/// A colorful, collapsed-by-default [ExpansionTile] wrapper for a secondary
/// control panel (Basket Control, Grid Controls, ...) -- keeps the screen
/// uncluttered while still color-coding each panel's purpose at a glance.
class _ColorAccentExpansionPanel extends StatelessWidget {
  const _ColorAccentExpansionPanel({
    required this.accent,
    required this.icon,
    required this.title,
    required this.child,
    this.subtitle,
  });

  final MaterialColor accent;
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    // Dark mode gets a dark surface card with the accent reserved for the
    // icon/title/border -- never as a light pastel fill, which glares
    // badly against a dark surface screen.
    final panelFill = isDark ? const Color(0xFF1E222D) : accent.shade50;
    final accentColor = isDark ? accent.shade300 : accent.shade700;
    final titleColor = isDark ? accent.shade300 : accent.shade900;
    final subtitleColor = isDark ? accent.shade200 : accent.shade700;
    return Theme(
      data: theme.copyWith(dividerColor: Colors.transparent),
      child: Container(
        decoration: BoxDecoration(
          color: panelFill,
          border: Border.all(color: accent.shade400),
          borderRadius: BorderRadius.circular(12),
        ),
        clipBehavior: Clip.antiAlias,
        child: ExpansionTile(
          leading: Icon(icon, color: accentColor),
          iconColor: accentColor,
          collapsedIconColor: accentColor,
          title: Text(
            title,
            style: theme.textTheme.titleSmall?.copyWith(color: titleColor, fontWeight: FontWeight.bold),
          ),
          subtitle: subtitle != null
              ? Text(subtitle!, style: theme.textTheme.bodySmall?.copyWith(color: subtitleColor))
              : null,
          children: [Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 16), child: child)],
        ),
      ),
    );
  }
}

class _PositionGroupCard extends StatelessWidget {
  const _PositionGroupCard({
    required this.groupKey,
    required this.positions,
    required this.pendingOrders,
    required this.onClose,
    required this.onModify,
    required this.runnerIsolationArmed,
    required this.onSetRunnerIsolation,
    required this.letItRunArmed,
    required this.onSetLetItRun,
    required this.onScaleIn,
    required this.onResetZone,
    required this.onModifyGrid,
  });

  final String groupKey;

  /// This group's filled legs. May be empty: a grid whose legs are all still
  /// resting has a card built entirely from [pendingOrders].
  final List<BasketPosition> positions;

  /// This group's working orders -- the legs waiting at the broker.
  final List<PendingOrder> pendingOrders;

  final ValueChanged<int> onClose;
  final bool Function(ModifySlTpPayload) onModify;
  final bool runnerIsolationArmed;
  final void Function(String orderId, bool enabled) onSetRunnerIsolation;

  /// Whether this app last asked for "Let it run" on this grid. Optimistic,
  /// like [runnerIsolationArmed] -- see [AccountSnapshot.letItRunOrderIds].
  final bool letItRunArmed;
  final void Function(String orderId, bool letItRun) onSetLetItRun;
  final void Function(String symbol, OrderSide side, double volume, double stopLoss) onScaleIn;
  final void Function(String orderId) onResetZone;
  final bool Function(ModifyGridPayload) onModifyGrid;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final totalPnl = positions.fold<double>(0, (sum, p) => sum + p.floatingPnl);
    final isProfit = totalPnl >= 0;
    final pnlColor = isProfit ? Colors.green.shade700 : theme.colorScheme.error;
    // Identity comes from whichever legs this group actually has. A grid
    // that has filled nothing yet is described entirely by its resting
    // orders, which carry the same symbol/direction/orderId as the
    // positions it will eventually have.
    final symbol = positions.isNotEmpty ? positions.first.symbol : pendingOrders.first.symbol;
    final direction = positions.isNotEmpty ? positions.first.direction : pendingOrders.first.direction;
    // `groupKey` falls back to the symbol when the leg has no real
    // orderId (a single, ungrouped position) -- a group-wide SL/TP edit
    // only makes sense when this card represents an actual grid/tranche
    // group the EA can match legs against by that id.
    final rawOrderId = positions.isNotEmpty ? positions.first.orderId : pendingOrders.first.orderId;
    final isRealGroup = rawOrderId.isNotEmpty;
    // Runner Isolation only exists for Strategy X grids -- the EA looks the
    // orderId up in its grid-deploy registry and rejects anything else, so
    // don't offer the switch on tranche (A/B/C) groups at all. A grid with
    // no fills yet is still a grid: its resting legs identify it just as
    // well as filled ones would.
    final isGridGroup = isRealGroup &&
        (positions.any((p) => p.tranche.startsWith('Grid-L')) || pendingOrders.any((o) => o.isGridLeg));
    final directionColor = direction == OrderSide.sell ? Colors.deepOrange : Colors.blue;
    final restingLegs = pendingOrders.toList()
      ..sort((a, b) {
        final byLevel = (a.level ?? 1 << 30).compareTo(b.level ?? 1 << 30);
        return byLevel != 0 ? byLevel : a.price.compareTo(b.price);
      });

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      clipBehavior: Clip.antiAlias,
      // Direction stripe: quick visual scan of BUY (blue) vs SELL (orange)
      // without reading text. A left border rather than the obvious
      // IntrinsicHeight + stretched Row: ExpansionTile reports only its
      // header in its intrinsic height, so IntrinsicHeight sized this card
      // to the COLLAPSED tile and the expanded panels below overflowed it --
      // silently, because the Card clips. A border needs no intrinsic pass
      // and grows with the tile.
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: direction == null ? null : Border(left: BorderSide(color: directionColor, width: 4)),
        ),
        child: ExpansionTile(
          dense: true,
          tilePadding: const EdgeInsets.symmetric(horizontal: 12),
          childrenPadding: EdgeInsets.zero,
          title: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  '$symbol · $groupKey',
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              // Scale In needs the group's side to mirror it, which
              // only an EA that reports BASKET_STATUS `direction`
              // provides -- and something already open to mirror.
              if (direction != null && positions.isNotEmpty)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.add_circle_outline, size: 18),
                  tooltip: 'Scale In: add another $symbol position in this direction',
                  onPressed: () => _showScaleInSheet(context),
                ),
              // Group SL/TP editing goes through MODIFY_SL_TP, which only
              // ever touches positions -- so it needs at least one.
              // A grid with nothing filled edits through Edit grid instead.
              if (isRealGroup && positions.isNotEmpty)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.tune, size: 18),
                  tooltip: 'Edit SL/TP for this whole group',
                  onPressed: () => _showGroupEditSheet(context, rawOrderId, symbol),
                ),
              // A group with nothing filled has no floating P&L to show --
              // a resting order has cost nothing yet.
              if (positions.isNotEmpty) _PnlBadge(value: totalPnl, color: pnlColor),
            ],
          ),
          subtitle: Text(_groupSubtitle(), style: theme.textTheme.bodySmall),
          children: [
            if (isGridGroup)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                child: _ColorAccentExpansionPanel(
                  accent: Colors.amber,
                  icon: Icons.grid_view,
                  title: 'Grid Controls',
                  subtitle: 'Let it run · Runner Isolation · Reset Zone',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        value: letItRunArmed,
                        onChanged: (letItRun) => _confirmLetItRun(context, rawOrderId, letItRun),
                        title: Row(
                          children: [
                            const Text('Let it run'),
                            const SizedBox(width: 6),
                            const FeatureInfoIcon(
                              title: 'Let it run (give-back lock off, trailing stop on)',
                              explanation:
                                  'A Scalp Grid cycle normally has two exits: its profit target, and a '
                                  'give-back lock that banks whatever is left once the grid hands back '
                                  'a set percentage of its best moment. On a small cycle the lock '
                                  'fires first and often -- that is what closes a grid "early" for a '
                                  'few dollars when nothing hit SL or TP.\n\n'
                                  'Switching this on suspends the give-back lock for THIS grid only, '
                                  'so the cycle runs on to its profit target or its outer stop loss, '
                                  'and arms the EA\'s Chandelier ATR trailing stop on whatever legs '
                                  'are open -- one or two is fine, it does not wait for the rest of '
                                  'the ladder. Protection becomes a stop that follows price up rather '
                                  'than a fixed percentage off the peak.\n\n'
                                  'It stays set across cycles until you switch it back off. Switching '
                                  'off restores your original give-back percentage, but does NOT '
                                  'remove the trailing stop -- the EA never widens a stop that is '
                                  'already protecting an open position.\n\n'
                                  'Optimistic: nothing reports this back from the EA, so the switch '
                                  'shows what this phone last asked for. Check the Experts tab to '
                                  'confirm.',
                              example:
                                  'Balance 10,000, target 0.25% (\$25), give-back arm 0.15% (\$15) / 40%:\n'
                                  'Peak \$17 -> lock armed -> price slips -> closed at \$7.50\n'
                                  '-> With Let it run: no give-back close.\n'
                                  '   Runs to \$25, or the trailing stop takes it on the way.',
                            ),
                          ],
                        ),
                        subtitle: const Text(
                          'Stop banking small give-backs on this grid; protect it with a trailing stop instead',
                        ),
                      ),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        value: runnerIsolationArmed,
                        onChanged: (enabled) => onSetRunnerIsolation(rawOrderId, enabled),
                        title: Row(
                          children: [
                            const Text('Runner Isolation'),
                            const SizedBox(width: 6),
                            const FeatureInfoIcon(
                              title: 'Runner Isolation',
                              explanation:
                                  'While armed, the EA keeps re-checking this grid (and only this '
                                  'grid -- never other grids or accounts): its open legs are ranked '
                                  'worst-first by floating P&L per lot, the best third stays '
                                  'protected as runners, and any worst-ranked leg is closed the '
                                  'moment its price recovers past its own fee-inclusive breakeven '
                                  '(entry + spread + commission + swap) plus a small pip buffer -- '
                                  'so every harvest banks a real net profit, and the best entries '
                                  'are left to run. The protected fraction and pip buffer are EA '
                                  'inputs (InpRunnerProtectPct, default 33%; InpRunnerBufferPips, '
                                  'default 1). The rule disarms itself once the grid has no legs '
                                  'left. This switch is optimistic: nothing reports the armed '
                                  'state back, so after an auto-disarm re-arm to be sure.',
                              example:
                                  'BUY grid, 6 legs open, armed:\n'
                                  'Best 2 legs (highest P&L/lot): protected runners\n'
                                  'Worst leg entry 1.1000, fees ~0.8 pips\n'
                                  '-> harvested when bid > 1.10018\n'
                                  '   (breakeven 1.10008 + 1 pip buffer)',
                            ),
                          ],
                        ),
                        subtitle: const Text(
                          'Bank small profits on the worst legs as price recovers; let the best legs run',
                        ),
                      ),
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Row(
                          children: [
                            const Text('Edit grid'),
                            const SizedBox(width: 6),
                            const FeatureInfoIcon(
                              title: 'Edit grid (shared stop, TP buckets, leg sizes)',
                              explanation:
                                  'A grid deploys one ladder of legs and gives every one of them the '
                                  'SAME outer stop loss. Until now that stop was fixed at deploy: the '
                                  'only way to change it was to cancel the whole grid and redeploy.\n\n'
                                  'This edits it in place. The new stop is applied to the legs still '
                                  'resting at the broker AND to the legs that have already filled, '
                                  'because they all share it -- which is why widening it costs more '
                                  'than it looks. A five-leg grid with two fills has all five exposed '
                                  'to the new stop, so the sheet shows the projected risk across both, '
                                  'not just the resting ones.\n\n'
                                  'You can also re-price the TP1/TP2/TP3 buckets and resize individual '
                                  'resting legs. Resizing cancels that leg and places a replacement at '
                                  'the same price, so it gets a new ticket.\n\n'
                                  'A grid that is still Dormant/Pending can be edited too -- it has no '
                                  'orders yet, so the change simply applies when price reaches its '
                                  'range and it activates.',
                              example:
                                  'BUY grid, outer SL 1.1900, 2 legs filled at 1.2000/1.1980,\n'
                                  '3 resting at 1.1960/1.1940/1.1920, 0.10 lots each:\n'
                                  'Widen SL to 1.1850\n'
                                  '-> all 5 legs re-stopped, not just the 3 resting\n'
                                  '-> projected risk rises on the 2 fills as well',
                            ),
                          ],
                        ),
                        subtitle: const Text(
                          'Change this grid\'s shared stop loss, TP buckets, or the size of its resting legs',
                        ),
                        trailing: OutlinedButton(
                          onPressed: () => _showModifyGridSheet(context, rawOrderId, symbol, restingLegs),
                          child: const Text('Edit'),
                        ),
                      ),
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Row(
                          children: [
                            const Text('Reset Zone'),
                            const SizedBox(width: 6),
                            const FeatureInfoIcon(
                              title: 'Zone Exhaustion Guard / Reset Zone',
                              explanation:
                                  'Each grid level tracks its own win count: the first fill+TP is win '
                                  '#1, and every further genuine take-profit win at that SAME level '
                                  'immediately resubmits a fresh order there -- up to InpMaxZoneRearms '
                                  '(default 3) total wins. This stops the "Last Trade Trap", where one '
                                  'price level keeps refilling and hitting TP indefinitely, each cycle '
                                  'carrying full risk for shrinking edge. Once a level hits that cap it '
                                  'stops re-arming (a stop-out or manual close never counts as a win, '
                                  'and never re-arms either).\n\n'
                                  'A fresh grid deploy always starts every level unexhausted -- this '
                                  'button is the manual override for mid-deploy: it clears every '
                                  'currently-exhausted level in THIS grid only and immediately '
                                  'resubmits a fresh order at each one.',
                              example:
                                  'InpMaxZoneRearms = 3, one level:\n'
                                  'Fill -> TP (win 1) -> re-armed\n'
                                  'Fill -> TP (win 2) -> re-armed\n'
                                  'Fill -> TP (win 3) -> EXHAUSTED, no re-arm\n'
                                  '-> Reset Zone clears it and places a fresh order there',
                            ),
                          ],
                        ),
                        subtitle: const Text('Clear this grid\'s exhausted levels and re-arm fresh orders at each'),
                        trailing: OutlinedButton(
                          onPressed: () => _confirmResetZone(context, rawOrderId, symbol),
                          child: const Text('Reset'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            for (final position in positions)
              _TranchePositionRow(position: position, onClose: onClose, onModify: onModify),
            if (restingLegs.isNotEmpty) ...[
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                child: Text(
                  'Resting orders',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.outline,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              for (final order in restingLegs) _PendingOrderRow(order: order),
            ],
          ],
        ),
      ),
    );
  }

  /// "2 tranche(s) open · 3 pending", dropping whichever half is zero.
  String _groupSubtitle() {
    final parts = <String>[
      if (positions.isNotEmpty) '${positions.length} tranche(s) open',
      if (pendingOrders.isNotEmpty) '${pendingOrders.length} pending',
    ];
    return parts.join(' · ');
  }

  Future<void> _showScaleInSheet(BuildContext context) async {
    final side = positions.first.direction!;
    final symbol = positions.first.symbol;
    // Prefill with the group's smallest leg and its current stop -- a live
    // SL on the same symbol/side is side-correct by construction, which is
    // the best client-side sanity available here (no live tick for
    // arbitrary symbols on this tab); a wrong-side edit comes back as a
    // REJECTED trade update from the EA/broker.
    double? smallestVolume;
    double? currentSl;
    for (final position in positions) {
      final volume = position.volume;
      if (volume != null && (smallestVolume == null || volume < smallestVolume)) smallestVolume = volume;
      currentSl ??= position.sl;
    }

    final result = await showModalBottomSheet<({double volume, double stopLoss})>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) =>
          _ScaleInSheet(symbol: symbol, side: side, initialVolume: smallestVolume, initialStopLoss: currentSl),
    );
    if (result == null || !context.mounted) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Scale in?'),
        content: Text(
          'This opens an additional ${side.wireValue} ${result.volume} lots on $symbol at market '
          'with SL ${result.stopLoss}. It is submitted as a fresh order, so it appears as its own '
          'group below, not inside this one.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Scale In')),
        ],
      ),
    );
    if (confirmed == true) onScaleIn(symbol, side, result.volume, result.stopLoss);
  }

  /// Both directions are confirmed, not just switching on: turning "Let it
  /// run" back off re-arms a lock that can close the cycle on the very next
  /// sweep, so it is every bit as consequential as suspending it.
  Future<void> _confirmLetItRun(BuildContext context, String orderId, bool letItRun) async {
    final symbol = positions.first.symbol;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(letItRun ? 'Let this grid run?' : 'Re-arm the give-back lock?'),
        content: Text(
          letItRun
              ? 'Suspends the give-back lock on this $symbol grid, so the cycle runs on to its profit '
                    'target or its outer stop loss instead of banking a percentage off its peak, and arms a '
                    'Chandelier ATR trailing stop on its open legs.\n\n'
                    'Only this grid is affected -- never other grids, never other accounts. It stays set '
                    'across cycles until you switch it back off. Switching off restores your give-back '
                    'percentage but leaves the trailing stop in place.'
              : 'Re-arms the give-back lock on this $symbol grid at the percentage it was deployed with. '
                    'If the grid is already past its arm level and off its peak, this can close the cycle '
                    'within seconds.\n\n'
                    'The trailing stop already on the open legs stays -- the EA never widens a stop that is '
                    'protecting an open position.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(letItRun ? 'Let it run' : 'Re-arm'),
          ),
        ],
      ),
    );
    if (confirmed == true) onSetLetItRun(orderId, letItRun);
  }

  Future<void> _confirmResetZone(BuildContext context, String orderId, String symbol) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Reset Zone?'),
        content: Text(
          'This clears every currently-exhausted level in this $symbol grid and '
          'immediately places a fresh pending order at each one. Only affects this grid -- never '
          'other grids or accounts.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Reset')),
        ],
      ),
    );
    if (confirmed == true) onResetZone(orderId);
  }

  Future<void> _showGroupEditSheet(BuildContext context, String orderId, String symbol) async {
    final result = await showModalBottomSheet<_ModifySlTpResult>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => Consumer(
        builder: (_, ref, __) => _ModifySlTpSheet(
          title: '$symbol · $orderId',
          subtitle: 'Applies to every leg in this group at once (${positions.length} tranche(s)).',
          showPipsFields: ref.watch(featureFlagsProvider).showPipsFields,
        ),
      ),
    );
    if (result != null) {
      onModify(ModifySlTpPayload(orderId: orderId, mode: result.mode, sl: result.sl, tp: result.tp));
    }
  }

  Future<void> _showModifyGridSheet(
    BuildContext context,
    String orderId,
    String symbol,
    List<PendingOrder> restingLegs,
  ) async {
    final currentOuterSl = _currentOuterSl();
    final result = await showModalBottomSheet<_ModifyGridResult>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => _ModifyGridSheet(
        orderId: orderId,
        symbol: symbol,
        positions: positions,
        restingLegs: restingLegs,
        currentOuterSl: currentOuterSl,
      ),
    );
    if (result == null || !context.mounted) return;

    // Spell out that a shared stop reaches the filled legs too -- the whole
    // point the risk figure exists to make, and the one thing a trader
    // moving "the grid's stop" is most likely to have not considered.
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Apply grid changes?'),
        content: Text(result.confirmationText),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Apply')),
        ],
      ),
    );
    if (confirmed == true) onModifyGrid(result.payload);
  }

  /// The stop this grid's legs currently carry. Every leg of a grid shares
  /// one outer SL by construction (the EA stamps it onto each at submit), so
  /// the first leg reporting one -- filled or resting -- has the grid's.
  double? _currentOuterSl() {
    for (final position in positions) {
      if (position.sl != null) return position.sl;
    }
    for (final order in pendingOrders) {
      if (order.sl != null) return order.sl;
    }
    return null;
  }
}

/// A small rounded, color-filled chip showing a signed P&L figure -- the
/// compact card's "green/red status badge" for floating profit/loss.
class _PnlBadge extends StatelessWidget {
  const _PnlBadge({required this.value, required this.color});

  final double value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
      child: Text(
        value.toStringAsFixed(2),
        style: TextStyle(color: color, fontWeight: FontWeight.bold, fontSize: 12),
      ),
    );
  }
}

class _TranchePositionRow extends StatelessWidget {
  const _TranchePositionRow({required this.position, required this.onClose, required this.onModify});

  final BasketPosition position;
  final ValueChanged<int> onClose;
  final bool Function(ModifySlTpPayload) onModify;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pnlColor = position.floatingPnl >= 0 ? Colors.green.shade700 : theme.colorScheme.error;
    final digits = _priceDigits(position);

    return Dismissible(
      key: ValueKey('position-${position.ticket}'),
      direction: DismissDirection.horizontal,
      background: _SwipeBackground(
        alignment: Alignment.centerLeft,
        color: Colors.blueAccent,
        icon: Icons.edit,
        label: 'Edit',
      ),
      secondaryBackground: _SwipeBackground(
        alignment: Alignment.centerRight,
        color: theme.colorScheme.error,
        icon: Icons.close,
        label: 'Close',
      ),
      confirmDismiss: (direction) async {
        if (direction == DismissDirection.endToStart) {
          await _confirmClose(context);
        } else {
          await _showEditSheet(context);
        }
        // The row is never actually removed by the swipe itself -- it
        // disappears from the list on its own once the next BASKET_STATUS
        // broadcast confirms the position is gone.
        return false;
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('${position.tranche} · #${position.ticket}', style: theme.textTheme.bodySmall),
                _PnlBadge(value: position.floatingPnl, color: pnlColor),
              ],
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                if (position.volume != null) _InfoChip(label: '${position.volume!.toStringAsFixed(2)} lots'),
                if (position.openPrice != null)
                  _InfoChip(label: 'Entry ${position.openPrice!.toStringAsFixed(digits)}'),
                if (position.currentPrice != null)
                  _InfoChip(label: 'Now ${position.currentPrice!.toStringAsFixed(digits)}'),
                _InfoChip(label: 'swap ${position.swap.toStringAsFixed(2)}'),
                _InfoChip(label: 'comm ${position.commission.toStringAsFixed(2)}'),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // BasketPosition doesn't carry the symbol's digit count -- 5/3-digit
  // (fractional pip) symbols are the common case for FX/metals, so default
  // there and fall back to 2 for anything with an obviously larger price
  // (indices/crypto quoted with few or no decimals).
  int _priceDigits(BasketPosition position) {
    final reference = position.currentPrice ?? position.openPrice ?? 0;
    return reference >= 50 ? 2 : 5;
  }

  Future<void> _confirmClose(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Close position?'),
        content: Text(
          'This immediately force-closes ${position.symbol} ${position.tranche} ticket #${position.ticket} at market.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Close')),
        ],
      ),
    );
    if (confirmed == true) onClose(position.ticket);
  }

  Future<void> _showEditSheet(BuildContext context) async {
    final result = await showModalBottomSheet<_ModifySlTpResult>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => Consumer(
        builder: (_, ref, __) => _ModifySlTpSheet(
          title: '${position.symbol} · ${position.tranche} · #${position.ticket}',
          initialSl: position.sl,
          initialTp: position.tp,
          showApplyToAll: true,
          applyToAllLabel: 'Apply to all active ${position.symbol} positions',
          showPipsFields: ref.watch(featureFlagsProvider).showPipsFields,
          infoRows: [
            _EditSheetRow(label: 'Floating P/L', value: position.floatingPnl.toStringAsFixed(2)),
            _EditSheetRow(label: 'Swap', value: position.swap.toStringAsFixed(2)),
            _EditSheetRow(label: 'Commission', value: position.commission.toStringAsFixed(2)),
          ],
        ),
      ),
    );
    if (result != null) {
      onModify(
        ModifySlTpPayload(
          ticket: position.ticket,
          mode: result.mode,
          applyToAll: result.applyToAll,
          sl: result.sl,
          tp: result.tp,
        ),
      );
    }
  }
}

/// One resting grid leg inside a group card -- an order waiting at the
/// broker, not a position.
///
/// Deliberately quieter than [_TranchePositionRow] and with no swipe
/// actions: it has no floating P&L to badge (it has cost nothing yet), and
/// the only edits offered on a resting leg go through the group's Edit grid
/// sheet, which can price the change against the whole ladder. A per-row
/// cancel would be the one destructive action on this screen with no risk
/// figure attached to it.
class _PendingOrderRow extends StatelessWidget {
  const _PendingOrderRow({required this.order});

  final PendingOrder order;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    // Same heuristic _TranchePositionRow uses -- a pending order carries no
    // digit count either.
    final digits = order.price >= 50 ? 2 : 5;

    return Opacity(
      // Resting, not working for you yet -- dimmed so a glance down the card
      // separates committed legs from waiting ones without reading labels.
      opacity: 0.72,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.schedule, size: 13, color: muted),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    '${order.tranche.isEmpty ? 'Pending' : order.tranche} · #${order.ticket}',
                    style: theme.textTheme.bodySmall?.copyWith(color: muted),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                if (order.type != null) _InfoChip(label: order.type!.label),
                _InfoChip(label: '${order.volume.toStringAsFixed(2)} lots'),
                _InfoChip(label: 'Entry ${order.price.toStringAsFixed(digits)}'),
                if (order.sl != null) _InfoChip(label: 'SL ${order.sl!.toStringAsFixed(digits)}'),
                if (order.tp != null) _InfoChip(label: 'TP ${order.tp!.toStringAsFixed(digits)}'),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// A small, neutral, rounded chip for a single info fact (lot size, entry
/// price, current price, swap, commission) inside a compact trade row.
class _InfoChip extends StatelessWidget {
  const _InfoChip({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(label, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline)),
    );
  }
}

/// Result of [_ModifySlTpSheet]: [sl]/[tp] mean a price under
/// [SlTpMode.price] or a pips distance under [SlTpMode.pips]; [applyToAll]
/// is only ever true when the sheet was built with `showApplyToAll: true`.
typedef _ModifySlTpResult = ({double? sl, double? tp, SlTpMode mode, bool applyToAll});

/// Shared SL/TP editor bottom sheet for the single-ticket
/// ([ModifySlTpPayload.ticket]) and whole-group ([ModifySlTpPayload.orderId])
/// scopes. A [SegmentedButton] switches between [SlTpMode.price] (an
/// absolute price) and [SlTpMode.pips] (a distance from each targeted
/// position's own entry price) -- the input fields relabel and revalidate
/// for whichever is selected. When [showApplyToAll] is set, a
/// [SwitchListTile] lets the ticket scope batch the edit across every
/// position sharing this one's symbol. Note: leaving a field blank means
/// "leave that stop unchanged", not "clear it" -- MODIFY_SL_TP can't clear
/// an existing Stop Loss (CLAUDE.md: the EA never leaves a position
/// unprotected).
class _ModifySlTpSheet extends StatefulWidget {
  const _ModifySlTpSheet({
    required this.title,
    this.subtitle,
    this.initialSl,
    this.initialTp,
    this.infoRows,
    this.showApplyToAll = false,
    this.applyToAllLabel,
    this.showPipsFields = true,
  });

  final String title;
  final String? subtitle;
  final double? initialSl;
  final double? initialTp;
  final List<Widget>? infoRows;
  final bool showApplyToAll;
  final String? applyToAllLabel;

  /// When false the Price/Pips selector is hidden and the sheet works in
  /// absolute price only (Settings -> Pips Fields). `_mode` already defaults
  /// to [SlTpMode.price], so hiding the selector is enough -- nothing can
  /// move it off price. Unambiguous here because both scopes target
  /// positions on a single symbol, unlike the account-wide editor in Basket
  /// Control where one price across several symbols would be meaningless.
  final bool showPipsFields;

  @override
  State<_ModifySlTpSheet> createState() => _ModifySlTpSheetState();
}

class _ModifySlTpSheetState extends State<_ModifySlTpSheet> {
  late final TextEditingController _slController = TextEditingController(text: widget.initialSl?.toString() ?? '');
  late final TextEditingController _tpController = TextEditingController(text: widget.initialTp?.toString() ?? '');
  SlTpMode _mode = SlTpMode.price;
  bool _applyToAll = false;
  String? _error;

  @override
  void dispose() {
    _slController.dispose();
    _tpController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pipsMode = _mode == SlTpMode.pips;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(left: 20, right: 20, top: 20, bottom: 20 + MediaQuery.of(context).viewInsets.bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.title, style: theme.textTheme.titleMedium),
            if (widget.subtitle != null) ...[
              const SizedBox(height: 4),
              Text(widget.subtitle!, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline)),
            ],
            if (widget.infoRows != null) ...[const SizedBox(height: 16), ...widget.infoRows!],
            const SizedBox(height: 16),
            if (widget.showPipsFields) ...[
              SegmentedButton<SlTpMode>(
                segments: const [
                  ButtonSegment(value: SlTpMode.price, label: Text('Price')),
                  ButtonSegment(value: SlTpMode.pips, label: Text('Pips')),
                ],
                selected: {_mode},
                onSelectionChanged: (selection) => setState(() {
                  _mode = selection.first;
                  _error = null;
                }),
              ),
              const SizedBox(height: 12),
            ],
            TextField(
              controller: _slController,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                labelText: pipsMode ? 'Stop loss (pips, blank = unchanged)' : 'Stop loss (price, blank = unchanged)',
                isDense: true,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _tpController,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                labelText: pipsMode
                    ? 'Take profit (pips, blank = unchanged)'
                    : 'Take profit (price, blank = unchanged)',
                isDense: true,
              ),
            ),
            if (widget.showApplyToAll) ...[
              const SizedBox(height: 8),
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                value: _applyToAll,
                onChanged: (value) => setState(() => _applyToAll = value),
                title: Text(widget.applyToAllLabel ?? 'Apply to all active positions'),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error)),
            ],
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
                const SizedBox(width: 8),
                FilledButton(onPressed: _submit, child: const Text('Apply')),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _submit() {
    final pipsMode = _mode == SlTpMode.pips;
    final unit = pipsMode ? 'pips' : 'price';
    final slText = _slController.text.trim();
    final tpText = _tpController.text.trim();
    if (slText.isEmpty && tpText.isEmpty) {
      setState(() => _error = 'Enter a stop loss and/or take profit');
      return;
    }
    double? sl;
    if (slText.isNotEmpty) {
      sl = double.tryParse(slText);
      if (sl == null || sl <= 0) {
        setState(() => _error = 'Stop loss $unit must be a positive number');
        return;
      }
    }
    double? tp;
    if (tpText.isNotEmpty) {
      tp = double.tryParse(tpText);
      if (tp == null || (pipsMode && tp <= 0) || (!pipsMode && tp < 0)) {
        setState(() => _error = 'Take profit $unit must be ${pipsMode ? 'a positive number' : 'zero or more'}');
        return;
      }
    }
    Navigator.of(context).pop((sl: sl, tp: tp, mode: _mode, applyToAll: _applyToAll));
  }
}

/// Bottom sheet for the group header's Scale In button: fixed
/// symbol/direction (mirrored from the group), editable lots + Stop Loss.
/// SL is required -- EXECUTE_ORDER (bridge and EA both) rejects SL-less
/// orders, so there is no point offering the option here.
class _ScaleInSheet extends ConsumerStatefulWidget {
  const _ScaleInSheet({required this.symbol, required this.side, this.initialVolume, this.initialStopLoss});

  final String symbol;
  final OrderSide side;
  final double? initialVolume;
  final double? initialStopLoss;

  @override
  ConsumerState<_ScaleInSheet> createState() => _ScaleInSheetState();
}

class _ScaleInSheetState extends ConsumerState<_ScaleInSheet> {
  late final TextEditingController _volumeController = TextEditingController(
    text: widget.initialVolume?.toString() ?? '',
  );
  late final TextEditingController _slController = TextEditingController(
    text: widget.initialStopLoss?.toString() ?? '',
  );
  String? _error;

  @override
  void initState() {
    super.initState();
    // Drives the Cumulative Risk Preview's real-time recompute as the
    // trader types, same pattern as the Execution tab's Order Summary card.
    _volumeController.addListener(() => setState(() {}));
    _slController.addListener(() => setState(() {}));
    // Multi-Symbol Price Streaming: this group's symbol may not be the EA's
    // own attached chart symbol, so ask it to also stream live TICK/
    // SYMBOL_INFO for it -- otherwise [_newRiskUsd] has no price to work
    // from. Added to the shared watch set (see DashboardNotifier.watchSymbol)
    // rather than sent alone, so this doesn't clobber whatever the Execution
    // tab is already watching. Fire-and-forget: this sheet already shows its
    // own "no live price" fallback if the request never lands.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(dashboardProvider.notifier).watchSymbol(widget.symbol);
    });
  }

  @override
  void dispose() {
    _volumeController.dispose();
    _slController.dispose();
    // Stop watching once this sheet closes -- the Execution tab (or another
    // still-open sheet) keeps its own symbol watched independently, since
    // the set is shared and additive.
    ref.read(dashboardProvider.notifier).unwatchSymbol(widget.symbol);
    super.dispose();
  }

  /// This scale-in's own projected dollar risk: entry-to-stop price
  /// distance (entry approximated by the live ask/bid for the group's
  /// side, since this submits as a market order) converted to USD the same
  /// stopLossPoints*tickValue convention used everywhere else in the app
  /// (see RiskCalculator.calculateLotSize). Null when there's no live tick
  /// or symbol specs yet for this symbol -- the preview just shows $0 new
  /// risk in that case, same as an unset field.
  double? _newRiskUsd(DashboardState state) {
    final symbolInfo = state.symbolInfoForSymbol(widget.symbol);
    final tick = state.tickForSymbol(widget.symbol);
    if (symbolInfo == null || tick == null) return null;
    final volume = double.tryParse(_volumeController.text.trim());
    final stopLoss = double.tryParse(_slController.text.trim());
    if (volume == null || volume <= 0 || stopLoss == null || stopLoss <= 0) return null;
    final entry = widget.side == OrderSide.buy ? tick.ask : tick.bid;
    final distancePoints = (entry - stopLoss).abs() / symbolInfo.pipSize;
    return distancePoints * symbolInfo.tickValue * volume;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = ref.watch(dashboardProvider);
    final exposure = state.exposureForSymbol(widget.symbol);
    final volume = double.tryParse(_volumeController.text.trim()) ?? 0;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(left: 20, right: 20, top: 20, bottom: 20 + MediaQuery.of(context).viewInsets.bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Scale In · ${widget.symbol} ${widget.side.wireValue}', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              'Adds a market order in the same direction as this group. Lots and stop loss are '
              'prefilled from the group\'s smallest leg and current stop.',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _volumeController,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Volume (lots)', isDense: true),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _slController,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Stop loss (price, required)', isDense: true),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error)),
            ],
            const SizedBox(height: 16),
            CumulativeRiskPreview(
              openLots: exposure?.openLots ?? 0,
              pendingLots: exposure?.pendingLots ?? 0,
              newLots: volume,
              activeRiskUsd: exposure?.activeRiskUsd ?? 0,
              newRiskUsd: _newRiskUsd(state) ?? 0,
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
                const SizedBox(width: 8),
                FilledButton(onPressed: _submit, child: const Text('Review')),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _submit() {
    final volume = double.tryParse(_volumeController.text.trim());
    if (volume == null || volume <= 0) {
      setState(() => _error = 'Volume must be a positive lot size');
      return;
    }
    final stopLoss = double.tryParse(_slController.text.trim());
    if (stopLoss == null || stopLoss <= 0) {
      setState(() => _error = 'Stop loss is required and must be a positive price');
      return;
    }
    Navigator.of(context).pop((volume: volume, stopLoss: stopLoss));
  }
}

/// What [_ModifyGridSheet] hands back: the payload to send, plus the
/// sentence the confirm dialog shows. The text is built in the sheet
/// because that is where the live projection lives.
typedef _ModifyGridResult = ({ModifyGridPayload payload, String confirmationText});

/// Bottom sheet for Grid Controls' "Edit grid": the shared outer stop, the
/// TP1/TP2/TP3 bucket prices, and the size of each resting leg.
///
/// Deliberately not [_ModifySlTpSheet]. That sheet's Price/Pips model
/// assumes a per-position entry to measure a distance from, and its
/// "apply to all positions on this symbol" scope is account-shaped rather
/// than grid-shaped -- neither maps onto a ladder with one shared stop and
/// three price buckets.
///
/// The projection is the point of the sheet. A grid's outer stop is carried
/// by every leg, so moving it re-prices the legs that have already filled
/// as well as the ones still resting -- the risk row shows both, because
/// "I'm only moving the stop on the orders that haven't triggered" is the
/// natural and wrong reading of what this does.
class _ModifyGridSheet extends ConsumerStatefulWidget {
  const _ModifyGridSheet({
    required this.orderId,
    required this.symbol,
    required this.positions,
    required this.restingLegs,
    required this.currentOuterSl,
  });

  final String orderId;
  final String symbol;
  final List<BasketPosition> positions;
  final List<PendingOrder> restingLegs;
  final double? currentOuterSl;

  @override
  ConsumerState<_ModifyGridSheet> createState() => _ModifyGridSheetState();
}

class _ModifyGridSheetState extends ConsumerState<_ModifyGridSheet> {
  late final TextEditingController _slController = TextEditingController(
    text: widget.currentOuterSl?.toString() ?? '',
  );
  final TextEditingController _tp1Controller = TextEditingController();
  final TextEditingController _tp2Controller = TextEditingController();
  final TextEditingController _tp3Controller = TextEditingController();

  /// One volume field per resting leg, keyed by that leg's ticket and
  /// prefilled with its current size. A field left at its prefill sends no
  /// override, so an untouched sheet resizes nothing.
  late final Map<int, TextEditingController> _volumeControllers = {
    for (final leg in widget.restingLegs) leg.ticket: TextEditingController(text: leg.volume.toString()),
  };

  String? _error;

  /// Captured in [initState] rather than read in [dispose]: `ref` is not
  /// usable once this element is unmounted, and a bottom sheet can be torn
  /// down together with the tree above it (which is exactly what happens
  /// when a test ends with the sheet still open).
  DashboardNotifier? _notifier;

  @override
  void initState() {
    super.initState();
    // Live-recompute the projection as the trader types, same pattern the
    // Scale In sheet uses.
    _slController.addListener(() => setState(() {}));
    for (final controller in _volumeControllers.values) {
      controller.addListener(() => setState(() {}));
    }
    // The grid's symbol may not be the EA's attached chart symbol, so ask it
    // to stream SYMBOL_INFO for it -- without tick specs there is no USD
    // conversion and the projection can only show lots.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _notifier = ref.read(dashboardProvider.notifier);
      _notifier!.watchSymbol(widget.symbol);
    });
  }

  @override
  void dispose() {
    _slController.dispose();
    _tp1Controller.dispose();
    _tp2Controller.dispose();
    _tp3Controller.dispose();
    for (final controller in _volumeControllers.values) {
      controller.dispose();
    }
    _notifier?.unwatchSymbol(widget.symbol);
    super.dispose();
  }

  /// A grid deploys on one side, so any leg's direction is the ladder's.
  OrderSide? get _direction {
    for (final position in widget.positions) {
      if (position.direction != null) return position.direction;
    }
    for (final leg in widget.restingLegs) {
      if (leg.direction != null) return leg.direction;
    }
    return null;
  }

  /// Every leg of this grid at its post-edit volume -- filled ones at their
  /// real entry, resting ones at the price they would fill.
  List<GridLegRisk> _legs() {
    return [
      for (final position in widget.positions)
        if (position.openPrice != null && position.volume != null)
          GridLegRisk(isOpen: true, entryPrice: position.openPrice!, volume: position.volume!),
      for (final leg in widget.restingLegs)
        GridLegRisk(isOpen: false, entryPrice: leg.price, volume: _volumeFor(leg)),
    ];
  }

  double _volumeFor(PendingOrder leg) =>
      double.tryParse(_volumeControllers[leg.ticket]?.text.trim() ?? '') ?? leg.volume;

  /// The ladder's price span, which is what a shared stop has to clear.
  ({double lo, double hi})? _ladderBounds() {
    final prices = <double>[
      for (final position in widget.positions)
        if (position.openPrice != null) position.openPrice!,
      for (final leg in widget.restingLegs) leg.price,
    ];
    if (prices.isEmpty) return null;
    var lo = prices.first;
    var hi = prices.first;
    for (final price in prices) {
      if (price < lo) lo = price;
      if (price > hi) hi = price;
    }
    return (lo: lo, hi: hi);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = ref.watch(dashboardProvider);
    final symbolInfo = state.symbolInfoForSymbol(widget.symbol);
    final newSl = double.tryParse(_slController.text.trim());

    final projection = (symbolInfo != null && newSl != null)
        ? projectGridRiskForNewStop(
            legs: _legs(),
            currentOuterSl: widget.currentOuterSl,
            newOuterSl: newSl,
            tickValue: symbolInfo.tickValue,
            tickSize: symbolInfo.tickSize,
            accountBalance: state.balance,
          )
        : GridModifyProjection.zero;
    final hasProjection = projection.projectedRiskUsd > 0;

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(left: 20, right: 20, top: 20, bottom: 20 + MediaQuery.of(context).viewInsets.bottom),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Edit grid · ${widget.symbol} · ${widget.orderId}', style: theme.textTheme.titleMedium),
              const SizedBox(height: 4),
              Text(
                _scopeDescription(),
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _slController,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                  labelText: 'Outer stop loss (price, shared by every leg)',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(child: _tpField(_tp1Controller, 'TP1')),
                  const SizedBox(width: 8),
                  Expanded(child: _tpField(_tp2Controller, 'TP2')),
                  const SizedBox(width: 8),
                  Expanded(child: _tpField(_tp3Controller, 'TP3')),
                ],
              ),
              if (widget.restingLegs.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text('Resting leg sizes', style: theme.textTheme.labelMedium),
                const SizedBox(height: 4),
                Text(
                  'Changing a size cancels that leg and places a replacement at the same price, so it '
                  'gets a new ticket. Leave a field as-is to keep the leg untouched.',
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
                ),
                for (final leg in widget.restingLegs)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: TextField(
                      controller: _volumeControllers[leg.ticket],
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      // A leg with no decoded level can't be addressed by
                      // MODIFY_GRID's legVolumes, so don't offer to resize it.
                      enabled: leg.level != null,
                      decoration: InputDecoration(
                        labelText: leg.level != null
                            ? '${leg.tranche} @ ${leg.price} (lots)'
                            : '${leg.tranche} @ ${leg.price} - not resizable',
                        isDense: true,
                      ),
                    ),
                  ),
              ],
              const SizedBox(height: 16),
              _EditSheetRow(
                label: 'Legs affected',
                value: '${widget.positions.length} open · ${widget.restingLegs.length} resting',
              ),
              if (hasProjection) ...[
                _EditSheetRow(label: 'Risk now', value: projection.currentRiskUsd.toStringAsFixed(2)),
                _EditSheetRow(label: 'Risk after', value: projection.projectedRiskUsd.toStringAsFixed(2)),
                _EditSheetRow(
                  label: '  of which already open',
                  value: projection.openLegRiskUsd.toStringAsFixed(2),
                ),
                if (projection.projectedRiskPercent != null)
                  _EditSheetRow(
                    label: 'Risk after (% of balance)',
                    value: '${projection.projectedRiskPercent!.toStringAsFixed(2)}%',
                  ),
              ] else
                Text(
                  newSl == null
                      ? 'Enter a stop loss to see what it would cost.'
                      : 'No live specs for ${widget.symbol} yet -- risk preview unavailable.',
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
                ),
              if (hasProjection) ...[
                const SizedBox(height: 12),
                CumulativeRiskPreview(
                  openLots: _openLots(),
                  pendingLots: _pendingLots(),
                  // A stop move adds no volume; a resize's net change is
                  // already folded into the lot totals above.
                  newLots: 0,
                  activeRiskUsd: projection.currentRiskUsd,
                  newRiskUsd: projection.deltaUsd,
                  isDanger: projection.increasesRisk,
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(_error!, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error)),
              ],
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
                  const SizedBox(width: 8),
                  FilledButton(onPressed: () => _submit(projection), child: const Text('Review')),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tpField(TextEditingController controller, String label) => TextField(
        controller: controller,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: InputDecoration(labelText: label, hintText: 'blank = keep', isDense: true),
      );

  String _scopeDescription() {
    if (widget.positions.isEmpty) {
      return widget.restingLegs.isEmpty
          ? 'This grid has no orders yet. Changes apply when it activates.'
          : 'Applies to all ${widget.restingLegs.length} resting leg(s) in this grid.';
    }
    return 'The outer stop is shared, so it applies to this grid\'s '
        '${widget.positions.length} open leg(s) as well as its ${widget.restingLegs.length} resting one(s).';
  }

  double _openLots() {
    var total = 0.0;
    for (final position in widget.positions) {
      total += position.volume ?? 0;
    }
    return total;
  }

  double _pendingLots() {
    var total = 0.0;
    for (final leg in widget.restingLegs) {
      total += _volumeFor(leg);
    }
    return total;
  }

  void _submit(GridModifyProjection projection) {
    final slText = _slController.text.trim();
    double? outerSl;
    if (slText.isNotEmpty) {
      outerSl = double.tryParse(slText);
      if (outerSl == null || outerSl <= 0) {
        setState(() => _error = 'Outer stop loss must be a positive price');
        return;
      }
      // Same invariant the EA re-checks: one stop shared by the whole ladder
      // can only be valid on one side of it, so it must clear every leg, not
      // just the nearest.
      final bounds = _ladderBounds();
      final direction = _direction;
      if (bounds != null && direction != null) {
        final problem = validateGridOuterStopLoss(
          direction: direction,
          outerStopLoss: outerSl,
          rangeStart: bounds.lo,
          rangeEnd: bounds.hi,
        );
        if (problem != null) {
          setState(() => _error = problem);
          return;
        }
      }
      // Unchanged from what the legs already carry -- send nothing rather
      // than making the EA sweep every order and position for a no-op.
      if (widget.currentOuterSl != null && outerSl == widget.currentOuterSl) {
        outerSl = null;
      }
    }

    final tps = <double?>[];
    for (final controller in [_tp1Controller, _tp2Controller, _tp3Controller]) {
      final text = controller.text.trim();
      if (text.isEmpty) {
        tps.add(null);
        continue;
      }
      final value = double.tryParse(text);
      // 0 is allowed and meaningful: it clears that bucket's take-profit.
      if (value == null || value < 0) {
        setState(() => _error = 'Take profit prices must be zero or more');
        return;
      }
      tps.add(value);
    }

    final legVolumes = <GridLegVolume>[];
    for (final leg in widget.restingLegs) {
      final level = leg.level;
      if (level == null) continue;
      final text = _volumeControllers[leg.ticket]?.text.trim() ?? '';
      if (text.isEmpty) continue;
      final value = double.tryParse(text);
      if (value == null || value <= 0) {
        setState(() => _error = 'Leg sizes must be positive lot sizes');
        return;
      }
      if (value == leg.volume) continue; // untouched
      legVolumes.add(GridLegVolume(level: level, volume: value));
    }

    if (outerSl == null && tps.every((tp) => tp == null) && legVolumes.isEmpty) {
      setState(() => _error = 'Nothing to change -- edit the stop, a take profit, or a leg size');
      return;
    }

    final payload = ModifyGridPayload(
      orderId: widget.orderId,
      outerSL: outerSl,
      tp1: tps[0],
      tp2: tps[1],
      tp3: tps[2],
      legVolumes: legVolumes.isEmpty ? null : legVolumes,
    );
    Navigator.of(context).pop((payload: payload, confirmationText: _confirmationText(outerSl, projection)));
  }

  String _confirmationText(double? outerSl, GridModifyProjection projection) {
    final buffer = StringBuffer();
    if (outerSl != null && widget.positions.isNotEmpty) {
      final total = widget.positions.length + widget.restingLegs.length;
      buffer.write(
        'This grid has ${widget.positions.length} open leg(s) and ${widget.restingLegs.length} resting. '
        'Moving the shared stop to $outerSl changes the risk on all $total.',
      );
    } else if (outerSl != null) {
      buffer.write('Moves this grid\'s shared stop to $outerSl.');
    } else {
      buffer.write('Applies the requested changes to this grid.');
    }
    if (projection.projectedRiskUsd > 0) {
      buffer.write(
        ' Projected max loss ${projection.projectedRiskUsd.toStringAsFixed(2)} '
        '(currently ${projection.currentRiskUsd.toStringAsFixed(2)}).',
      );
    }
    if (widget.positions.isEmpty && widget.restingLegs.isEmpty) {
      buffer.write(' This grid has no orders yet, so the change takes effect when it activates.');
    }
    return buffer.toString();
  }
}

class _EditSheetRow extends StatelessWidget {
  const _EditSheetRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.outline)),
          Text(value, style: theme.textTheme.bodyMedium),
        ],
      ),
    );
  }
}

class _SwipeBackground extends StatelessWidget {
  const _SwipeBackground({required this.alignment, required this.color, required this.icon, required this.label});

  final Alignment alignment;
  final Color color;
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      color: color,
      alignment: alignment,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (alignment == Alignment.centerRight) ...[
            Text(label, style: const TextStyle(color: Colors.white)),
            const SizedBox(width: 8),
          ],
          Icon(icon, color: Colors.white),
          if (alignment == Alignment.centerLeft) ...[
            const SizedBox(width: 8),
            Text(label, style: const TextStyle(color: Colors.white)),
          ],
        ],
      ),
    );
  }
}
