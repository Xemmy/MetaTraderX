import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/layout/block_layout.dart';
import '../../../core/layout/block_layout_providers.dart';
import '../../../core/models/alert_rule.dart';
import '../../../core/models/basket_status.dart';
import '../../../core/models/execute_order.dart';
import '../../../core/models/modify_sl_tp.dart';
import '../../../core/models/reset_zone.dart';
import '../../../core/models/tp_ladder.dart';
import '../../../core/network/connection_status.dart';
import '../../../core/settings/feature_flags_providers.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/position_average_calculator.dart';
import '../../../core/utils/price_format.dart';
import '../../../core/utils/rank_legs.dart';
import '../../../core/utils/symbol_breakeven_calculator.dart';
import '../../../widgets/exp/exp_tab_headers.dart';
import '../../activity/widgets/alerts_panel.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../../dashboard/state/dashboard_notifier.dart';
import '../../dashboard/state/dashboard_state.dart';
import '../../dashboard/widgets/emergency_actions_panel.dart';
import '../../dashboard/widgets/emergency_panel.dart';
import '../../main/state/selected_tab_provider.dart';
import '../../../widgets/blocks/block_renderer.dart';
import '../../../widgets/view_memory.dart';
import '../../../widgets/panel_toggle_header.dart';
import '../positions_blocks.dart';
import '../widgets/blocked_action_card.dart';
import '../widgets/exposure_strip.dart';
import '../widgets/pair_averages_section.dart';
import '../widgets/position_group_card.dart';
import '../widgets/positions_summary_tile.dart';
import '../widgets/sheets/close_by_rank_sheet.dart';
import '../widgets/sheets/close_combined_sheet.dart';
import '../widgets/sheets/edit_sheet_row.dart';
import '../widgets/sheets/modify_sl_tp_sheet.dart';
import '../widgets/sheets/scale_in_sheet.dart';
import '../widgets/sheets/tp_ladder_sheet.dart';
import '../widgets/unmanaged_position_card.dart';

/// Positions tab (CLAUDE.md Phase 1): a red, collapsed-by-default
/// [EmergencyPanel] for the most destructive actions (Close All/Nuke
/// All/Reverse All/Panic Break-Even) pinned at the top, a foldable blue
/// "Basket Control" panel for routine basket-wide tools underneath it, then
/// a compact, color-coded, expandable list subscribed to the WSS trade
/// state stream (via [dashboardProvider]'s BASKET_STATUS-derived state),
/// grouped by orderId so each pair expands to show Tranche A/B/C with
/// individual floating P&L. Swipe left to close a leg, swipe right to
/// inspect/edit it.
///
/// The bulk of this screen's widgets live in `features/positions/widgets/`
/// (Phase 7a): [PositionGroupCard] and friends, [UnmanagedSectionHeader]/
/// [UnmanagedPositionCard], [RescuePanel], [ProfitCyclePanel], and the
/// `sheets/` editors. This file stays a thin shell: layout, grouping, and
/// wiring notifier calls to the widgets below.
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

  final result = await showModalBottomSheet<ModifySlTpResult>(
    context: context,
    isScrollControlled: true,
    builder: (sheetContext) => Consumer(
      builder: (_, innerRef, __) => ModifySlTpSheet(
        title: '$symbol · $sideLabel · ${legs.length} position${legs.length == 1 ? '' : 's'}',
        subtitle: 'Applies to every $sideLabel on $symbol, leaving the other side alone.',
        showPipsFields: innerRef.watch(featureFlagsProvider).showPipsFields,
        // The $ amount here is the side's total -- the sheet shows average
        // entry and total volume, so a per-position amount (N x the risk,
        // N different stops) is never what it means.
        combinedMoney: CombinedMoneyContext(
          avgEntry: weightedAverageEntry(legs) ?? 0,
          totalVolume: totalLotsOf(legs),
          isBuy: side == OrderSide.buy,
          legCount: legs.length,
          symbolInfo: innerRef.watch(dashboardProvider).symbolInfoForSymbol(symbol),
        ),
        infoRows: [
          EditSheetRow(label: 'Average entry', value: formatQuoteDistance(weightedAverageEntry(legs) ?? 0)),
          EditSheetRow(
            label: 'Total volume',
            value: totalLotsOf(legs).toStringAsFixed(2),
          ),
        ],
      ),
    ),
  );
  if (result == null) return;

  ref
      .read(dashboardProvider.notifier)
      .modifySlTp(
        ModifySlTpPayload(
          ticket: legs.first.ticket,
          applyToAll: true,
          direction: side,
          mode: result.mode,
          sl: result.wireSl,
          tp: result.wireTp,
          slMoney: result.slMoney,
          slMoneySide: result.slMoneySide,
          tpMoney: result.tpMoney,
          moneyBasis: result.mode == SlTpMode.money ? MoneyBasis.combined : null,
        ),
      );
}

/// Opens the Take-Profit Ladder sheet for one SIDE of one symbol, and sends
/// it scoped by `ticket` + `direction` -- same "one ticket names the
/// symbol/side group" reading [_editSideSlTp] already uses, since
/// SET_TP_LADDER always means that scope (see setTpLadder.schema.ts).
///
/// [currentStatus] pre-fills the sheet from whatever the EA currently
/// reports armed for this side (only the unfired levels -- a fired level
/// has nothing left to edit), so re-opening the sheet shows the live truth
/// rather than a blank editor.
Future<void> _editTpLadder(
  BuildContext context,
  WidgetRef ref,
  List<BasketPosition> positions,
  String symbol,
  OrderSide side,
  TpLadderStatus? currentStatus,
) async {
  final legs = positions.where((p) => p.symbol == symbol && p.direction == side).toList();
  if (legs.isEmpty) return;
  final sideLabel = side == OrderSide.buy ? 'BUY' : 'SELL';
  final unfired = (currentStatus?.levels ?? const [])
      .where((l) => !l.fired)
      .map((l) => TpLadderLevel(price: l.price, percent: l.percent))
      .toList();

  final result = await showModalBottomSheet<TpLadderResult>(
    context: context,
    isScrollControlled: true,
    builder: (sheetContext) => Consumer(
      builder: (_, innerRef, __) => TpLadderSheet(
        title: '$symbol · $sideLabel Take-Profit Ladder',
        direction: side,
        showPipsFields: innerRef.watch(featureFlagsProvider).showPipsFields,
        initialLevels: unfired,
        infoRows: [
          EditSheetRow(label: 'Average entry', value: formatQuoteDistance(weightedAverageEntry(legs) ?? 0)),
          EditSheetRow(
            label: 'Total volume',
            value: totalLotsOf(legs).toStringAsFixed(2),
          ),
        ],
      ),
    ),
  );
  if (result == null) return;

  ref
      .read(dashboardProvider.notifier)
      .setTpLadder(
        TpLadderPayload(ticket: legs.first.ticket, direction: side, mode: result.mode, levels: result.levels),
      );
}

/// A price distance (ask - bid), matching what the EA's own
/// ComputeSymbolCloseBuffer reads from live bid/ask. Falls back to
/// spreadPoints x point when no tick is cached, and to null when neither is
/// available -- shared by every spot in this file that needs it, rather than
/// duplicating the fallback chain per call site.
double? _spreadForSymbol(DashboardState state, String symbol) {
  final tick = state.tickForSymbol(symbol);
  if (tick != null && tick.ask > 0 && tick.bid > 0) return tick.ask - tick.bid;
  final info = state.symbolInfoForSymbol(symbol);
  if (info != null && info.point > 0 && info.spreadPoints > 0) return info.spreadPoints * info.point;
  return null;
}

/// Opens the shared "Close at profit" sheet ([showBreakevenControlSheet])
/// for one symbol, scoped to whichever [positions] the caller passes
/// (managed or unmanaged) -- the per-position "Close at Profit" button on
/// [PositionCard] reuses the exact same control [PairAveragesSection]
/// already renders inline, just from a different entry point.
Future<void> _openCloseAtProfitSheet(
  BuildContext context,
  List<BasketPosition> positions,
  String symbol, {
  required bool commandable,
}) {
  return showBreakevenControlSheet(
    context,
    title: 'Close $symbol at profit',
    // Consumer, so the switch reflects the EA's live arm status once the
    // next BASKET_STATUS confirms it, rather than the state at open time.
    control: (_) => Consumer(
      builder: (_, innerRef, __) {
        final state = innerRef.watch(dashboardProvider);
        final notifier = innerRef.read(dashboardProvider.notifier);
        // Live legs of the same provenance (managed vs. hand-opened) the
        // caller scoped this to -- the two are never pooled on this screen.
        final managed = positions.isEmpty || positions.first.isManaged;
        final legs = (state.basketStatus?.positions ?? positions).where(
          (p) => p.symbol == symbol && p.isManaged == managed,
        );
        final netPnl = netPnlOf(legs);
        final info = state.symbolInfoForSymbol(symbol);
        final defaults = state.eaConfig?.symbolBreakevenDefaults;
        return SymbolBreakevenCloseControl(
          symbol: symbol,
          enabled: state.connectionStatus == WebSocketConnectionStatus.connected,
          outOfScope: !commandable,
          status: state.basketStatus?.symbolBreakevenCloseFor(symbol),
          intendedArmed: state.symbolBreakevenIntent.contains(symbol),
          netPnl: netPnl,
          previewBuffer: symbolCloseBufferPreview(
            spread: _spreadForSymbol(state, symbol),
            tickValue: info?.tickValue,
            tickSize: info?.tickSize,
            legs: [
              for (final p in legs)
                if (p.openPrice != null && p.volume != null)
                  SymbolLegSnapshot(openPrice: p.openPrice!, volume: p.volume!),
            ],
            flatFloor: defaults?.flatFloor,
            spreadMult: defaults?.spreadMult,
            pctOfPrice: defaults?.pctOfPrice,
          ),
          symbolBreakevenDefaults: defaults,
          onSetArmed: (armed, {targetProfitMoney, flatFloor, spreadMult, pctOfPrice}) =>
              notifier.setSymbolBreakevenClose(
                symbol: symbol,
                enabled: armed,
                targetProfitMoney: targetProfitMoney,
                flatFloor: flatFloor,
                spreadMult: spreadMult,
                pctOfPrice: pctOfPrice,
              ),
        );
      },
    ),
  );
}

/// The Lock SL @ BE equivalent of [_openCloseAtProfitSheet].
Future<void> _openLockSlBeSheet(BuildContext context, String symbol, {required bool commandable}) {
  return showBreakevenControlSheet(
    context,
    title: 'Move $symbol SL to breakeven',
    control: (_) => Consumer(
      builder: (_, innerRef, __) {
        final state = innerRef.watch(dashboardProvider);
        final notifier = innerRef.read(dashboardProvider.notifier);
        return SymbolBreakevenLockControl(
          symbol: symbol,
          enabled: state.connectionStatus == WebSocketConnectionStatus.connected,
          outOfScope: !commandable,
          status: state.basketStatus?.symbolBreakevenLockFor(symbol),
          intendedArmed: state.symbolBreakevenLockIntent.contains(symbol),
          onSetArmed: (armed, {thresholdMoney}) =>
              notifier.setSymbolBreakevenLock(symbol: symbol, enabled: armed, thresholdMoney: thresholdMoney),
        );
      },
    ),
  );
}

/// "New Tranche" on a hand-opened position's card: the same Scale In flow
/// [PositionGroupCard] offers on a managed grid (a fresh, independent EA
/// order mirroring this position's symbol/side), reused here so a hand-opened
/// trade gets the same affordance -- it submits a brand new order rather than
/// touching [position] itself, so it never depends on Basket Command Scope.
Future<void> _scaleInFromUnmanaged(BuildContext context, WidgetRef ref, BasketPosition position) async {
  final side = position.direction;
  if (side == null) return;
  final symbol = position.symbol;

  final result = await showModalBottomSheet<({double volume, double stopLoss})>(
    context: context,
    isScrollControlled: true,
    builder: (sheetContext) =>
        ScaleInSheet(symbol: symbol, side: side, initialVolume: position.volume, initialStopLoss: position.sl),
  );
  if (result == null || !context.mounted) return;

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Scale in?'),
      content: Text(
        'This opens an additional ${side.wireValue} ${result.volume} lots on $symbol at market '
        'with SL ${result.stopLoss}. It is submitted as a fresh order, independent of the '
        'hand-opened position it was offered from.',
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Scale In')),
      ],
    ),
  );
  if (confirmed == true) {
    ref
        .read(dashboardProvider.notifier)
        .submitOrder(symbol: symbol, side: side, volume: result.volume, stopLoss: result.stopLoss, comment: 'scale-in');
  }
}

/// What a group card or unmanaged position must satisfy under [_PositionsFilter].
enum _PositionsFilter { all, open, pending, unmanaged }

/// Whether [query] (already trimmed) matches this group/position by symbol,
/// ticket, or tranche -- the three identifiers Phase 7b promises search
/// covers. Empty query always matches, so the unfiltered screen is the
/// default.
bool _matchesSearch(
  String query, {
  Iterable<BasketPosition> positions = const [],
  Iterable<PendingOrder> pendingOrders = const [],
  String? groupKey,
}) {
  if (query.isEmpty) return true;
  final q = query.toLowerCase();
  if (groupKey != null && groupKey.toLowerCase().contains(q)) return true;
  for (final p in positions) {
    if (p.symbol.toLowerCase().contains(q) || p.ticket.toString().contains(q) || p.tranche.toLowerCase().contains(q)) {
      return true;
    }
  }
  for (final o in pendingOrders) {
    if (o.symbol.toLowerCase().contains(q) || o.ticket.toString().contains(q) || o.tranche.toLowerCase().contains(q)) {
      return true;
    }
  }
  return false;
}

/// Shown on Positions until the EA's first BASKET_STATUS arrives.
const kPositionsNotReportedText = 'The EA has not reported its positions yet.';

class PositionsTab extends ConsumerStatefulWidget {
  const PositionsTab({super.key});

  @override
  ConsumerState<PositionsTab> createState() => _PositionsTabState();
}

/// Sort order for the group card list, chosen from the filter bar's sliders
/// icon. Symbol is the list's natural (insertion) order, so it needs no
/// comparator of its own.
enum _SortMode { symbol, pnl }

/// What the trader had set up on this tab -- search, filter, sort, layout and
/// which panels were open. The tab is disposed whenever another one is shown
/// (the shell's PageView keeps only the visible page), so this is written to
/// the route's [PageStorage] on the way out and read back on the way in.
/// Session-only: the bucket lives and dies with the route, so a fresh launch
/// starts clean.
@immutable
class _PositionsViewMemo {
  const _PositionsViewMemo({
    required this.query,
    required this.searchExpanded,
    required this.filter,
    required this.sortMode,
    required this.flatView,
    required this.collapseGeneration,
    required this.emergencyExpanded,
    required this.basketExpanded,
    required this.averagesExpanded,
    required this.expandedUnmanaged,
  });

  final String query;
  final bool searchExpanded;
  final _PositionsFilter filter;
  final _SortMode sortMode;
  final bool flatView;

  /// Group cards key their expand state on it (see
  /// [PositionGroupCard.collapseSignal]); without it, "Collapse all" would
  /// undo itself after a tab hop.
  final int collapseGeneration;
  final bool emergencyExpanded;
  final bool basketExpanded;
  final bool averagesExpanded;
  final Set<String> expandedUnmanaged;
}

class _PositionsTabState extends ConsumerState<PositionsTab> {
  static const _viewMemoId = 'positions-tab-view';

  final _searchController = TextEditingController();

  /// Focused only when the trader opens search by hand. A restored search
  /// (see [_PositionsViewMemo]) or a tapped exposure row must not pop the
  /// keyboard, which `autofocus` would.
  final _searchFocus = FocusNode();
  PageStorageBucket? _viewBucket;
  bool _viewRestored = false;
  String _query = '';
  _PositionsFilter _filter = _PositionsFilter.all;
  _SortMode _sortMode = _SortMode.symbol;

  /// Whether the search field is showing -- collapsed to a bare icon by
  /// default so the filter bar reads closer to the compact mock, expanding
  /// into the full `TextField` only once tapped.
  bool _searchExpanded = false;

  /// Whether every group card should start expanded rather than collapsed.
  /// Folded into [PositionGroupCard]'s key below so flipping it actually
  /// rebuilds each card's `ExpansionTile` with the new `initiallyExpanded`
  /// value instead of leaving already-built tiles at whatever state the
  /// trader last left them in.
  bool _flatView = false;

  /// Bumped by "Collapse all" -- see [PositionGroupCard.collapseSignal].
  int _collapseGeneration = 0;

  /// Independent expand state for the Emergency Actions / Basket Control
  /// headers, which sit side-by-side (see [_buildEmergencyAndBasketRow])
  /// while each body renders full width below. Both start collapsed,
  /// matching the `ExpansionTile`-based behaviour these replaced.
  bool _emergencyExpanded = false;
  bool _basketExpanded = false;

  /// The three "Average entry per pair" panels sit behind one collapsed
  /// toggle: the [ExposureStrip] at the top already answers "how much is
  /// on", so the per-side detail only needs to be one tap away.
  bool _averagesExpanded = false;

  /// Hand-opened positions are grouped by symbol + side, and a group of two
  /// or more starts collapsed to one line -- 54 hand-opened legs used to be
  /// 54 full cards to scroll past. Holds the buckets the trader has toggled
  /// AWAY from their default (collapsed at size M, open at size L). Keys are
  /// [_unmanagedBucketKey].
  final Set<String> _expandedUnmanaged = <String>{};

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _viewBucket = PageStorage.maybeOf(context);
    if (_viewRestored) return;
    _viewRestored = true;
    final memo = _viewBucket?.readState(context, identifier: _viewMemoId);
    if (memo is! _PositionsViewMemo) return;
    _query = memo.query;
    _searchController.text = memo.query;
    _searchExpanded = memo.searchExpanded;
    _filter = memo.filter;
    _sortMode = memo.sortMode;
    _flatView = memo.flatView;
    _collapseGeneration = memo.collapseGeneration;
    _emergencyExpanded = memo.emergencyExpanded;
    _basketExpanded = memo.basketExpanded;
    _averagesExpanded = memo.averagesExpanded;
    _expandedUnmanaged
      ..clear()
      ..addAll(memo.expandedUnmanaged);
  }

  @override
  void deactivate() {
    _viewBucket?.writeState(
      context,
      _PositionsViewMemo(
        query: _query,
        searchExpanded: _searchExpanded,
        filter: _filter,
        sortMode: _sortMode,
        flatView: _flatView,
        collapseGeneration: _collapseGeneration,
        emergencyExpanded: _emergencyExpanded,
        basketExpanded: _basketExpanded,
        averagesExpanded: _averagesExpanded,
        expandedUnmanaged: {..._expandedUnmanaged},
      ),
      identifier: _viewMemoId,
    );
    super.deactivate();
  }

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(dashboardProvider);
    final notifier = ref.read(dashboardProvider.notifier);
    final flags = ref.watch(featureFlagsProvider);
    final layout = ref.watch(blockLayoutProvider(kPositionsScreen));
    // L on the positions list opens every grid card; L on the hand-opened
    // list opens every symbol bucket. M keeps both collapsed to one line.
    final positionsSize = layout.entryFor(PositionsBlocks.positions)?.size ?? BlockSize.medium;
    final handOpenedSize = layout.entryFor(PositionsBlocks.handOpened)?.size ?? BlockSize.medium;
    final bucketsOpenByDefault = handOpenedSize == BlockSize.large;
    final positions = state.basketStatus?.positions ?? const <BasketPosition>[];
    final pendingOrders = state.basketStatus?.pendingOrders ?? const <PendingOrder>[];
    final connected = state.connectionStatus == WebSocketConnectionStatus.connected;

    // What the EA will actually let a basket command touch right now. Every
    // confirmation dialog below is phrased from this, so none of them can
    // promise "every position" while the EA means something narrower.
    final basketScope = state.basketStatus?.basketScope ?? BasketCommandScope.eaOnly;

    // Positions and resting orders are grouped together under the same key,
    // so one grid is one card showing its complete state. That matters most
    // for a grid that has filled nothing yet: it has no positions at all,
    // and grouping only over `positions` (as this did before pending orders
    // were reported) left it invisible.
    //
    // Unmanaged (hand-opened / foreign-EA) positions are split out BEFORE
    // grouping rather than keyed alongside, and stay split even when the scope
    // brings them under EA control. Two reasons: they report `orderId: ""`, so
    // the empty-orderId fallback below would key them by symbol and silently
    // merge them into whichever grid card shares that symbol; and their
    // provenance is genuinely different information from whether a command can
    // reach them. What the scope changes is the CONTROLS the section offers,
    // not where the positions live.
    final managedPositions = positions.where((p) => p.isManaged).toList();
    final unmanagedPositions = positions.where((p) => !p.isManaged).toList();
    final combinedOverlapPositions = positionsWithBothManagedAndHandOpened(managedPositions, unmanagedPositions);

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
    final groupKeys = <String>[...grouped.keys, ...pendingGrouped.keys.where((key) => !grouped.containsKey(key))];

    // Phase 7b: search narrows by symbol/ticket/tranche, the filter chips
    // narrow by open vs pending-only vs unmanaged. Both apply only to the
    // group cards and the unmanaged section below -- Pending & Blocked,
    // Emergency and the per-pair averages stay exactly as they are, since
    // none of them is what "search my positions" means.
    final query = _query.trim();
    final filteredGroupKeys = groupKeys.where((key) {
      final groupPositions = grouped[key] ?? const <BasketPosition>[];
      final groupPending = pendingGrouped[key] ?? const <PendingOrder>[];
      switch (_filter) {
        case _PositionsFilter.unmanaged:
          return false;
        case _PositionsFilter.open:
          if (groupPositions.isEmpty) return false;
          break;
        case _PositionsFilter.pending:
          if (groupPositions.isNotEmpty) return false;
          break;
        case _PositionsFilter.all:
          break;
      }
      return _matchesSearch(query, positions: groupPositions, pendingOrders: groupPending, groupKey: key);
    }).toList();
    // The sliders icon's sort choice, applied after filtering so it never
    // changes which cards are visible -- only the order they render in.
    if (_sortMode == _SortMode.pnl) {
      filteredGroupKeys.sort((a, b) {
        final pnlA = (grouped[a] ?? const <BasketPosition>[]).fold<double>(0, (sum, p) => sum + p.floatingPnl);
        final pnlB = (grouped[b] ?? const <BasketPosition>[]).fold<double>(0, (sum, p) => sum + p.floatingPnl);
        return pnlB.compareTo(pnlA);
      });
    }
    final filteredUnmanagedPositions = _filter == _PositionsFilter.open || _filter == _PositionsFilter.pending
        ? const <BasketPosition>[]
        : unmanagedPositions.where((p) => _matchesSearch(query, positions: [p])).toList();

    // Hand-opened positions, bucketed by symbol + side in first-seen order.
    final unmanagedBuckets = <String, List<BasketPosition>>{};
    for (final p in filteredUnmanagedPositions) {
      unmanagedBuckets.putIfAbsent(_unmanagedBucketKey(p), () => []).add(p);
    }
    // What the lazy list below renders: a bucket header (String key) for any
    // bucket of 2+, followed by its cards only while expanded; a lone
    // position is just its card. A search expands everything, so a match is
    // never hidden inside a collapsed bucket.
    final unmanagedItems = <Object>[];
    for (final entry in unmanagedBuckets.entries) {
      if (entry.value.length == 1) {
        unmanagedItems.add(entry.value.single);
        continue;
      }
      unmanagedItems.add(entry.key);
      if (query.isNotEmpty || bucketsOpenByDefault != _expandedUnmanaged.contains(entry.key)) {
        unmanagedItems.addAll(entry.value);
      }
    }
    final pairCount = positions.map((p) => p.symbol).toSet().length;
    final hasAverages = managedPositions.isNotEmpty || unmanagedPositions.isNotEmpty;

    // The search/filter bar narrows BOTH the positions list and the
    // hand-opened list, so it sits above whichever of the two comes first on
    // screen -- never inside only one of them, or hiding that one would
    // leave a filter applied with no way to change it.
    final visibleIds = [for (final e in layout.visibleEntries) e.id];
    final positionsIdx = visibleIds.indexOf(PositionsBlocks.positions);
    final handOpenedIdx = visibleIds.indexOf(PositionsBlocks.handOpened);
    final filterBarOn = positionsIdx >= 0 && (handOpenedIdx < 0 || positionsIdx < handOpenedIdx)
        ? PositionsBlocks.positions
        : (handOpenedIdx >= 0 ? PositionsBlocks.handOpened : null);
    final showFilterBar = positions.isNotEmpty || pendingOrders.isNotEmpty;

    // Total BUY / SELL / NET lots per symbol across every position --
    // EA grids, hand-opened trades and rescue hedges together -- so a
    // hedged book reads as hedged without adding up three panels.
    final exposureStrip = ExposureStrip(
      positions: positions,
      currency: state.currency,
      isHedged: (ticket) => state.rescueForTicket(ticket) != null,
      onTapSymbol: (symbol) {
        _searchController.text = symbol;
        setState(() {
          _query = symbol;
          _searchExpanded = true;
        });
      },
    );

    final alertWidgets = <Widget>[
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
          onResetDailyLossLimit: connected ? () => notifier.resetDailyLossLimit() : null,
        ),
    ];

    final averagesWidgets = <Widget>[
      // What each pair actually cost, across every fill. Sits above the
      // per-deploy cards deliberately: a trader thinks in pairs, while
      // the cards below are keyed by grid deploy, so two grids on XAUUSD
      // would otherwise never show one XAUUSD average.
      if (hasAverages) ...[
        PanelToggleHeader(
          accent: context.tokens.brand,
          icon: Icons.functions,
          title: 'Averages per pair',
          collapsedHint: '$pairCount pair${pairCount == 1 ? '' : 's'} · entry, SL/TP, close at profit',
          expanded: _averagesExpanded,
          onTap: () => setState(() => _averagesExpanded = !_averagesExpanded),
        ),
        const SizedBox(height: 10),
      ],
      if (_averagesExpanded && managedPositions.isNotEmpty) ...[
        PairAveragesSection(
          currency: state.currency,
          positions: managedPositions,
          pendingOrders: pendingOrders,
          title: 'Average entry per pair — EA-managed',
          enabled: connected,
          onModifySide: (symbol, side) => _editSideSlTp(context, ref, managedPositions, symbol, side),
          onModifyTpLadder: (symbol, side) => _editTpLadder(
            context,
            ref,
            managedPositions,
            symbol,
            side,
            state.basketStatus?.tpLadderFor(symbol, side),
          ),
          tpLadderStatusFor: (symbol, side) => state.basketStatus?.tpLadderFor(symbol, side),
          onCloseByRank: (symbol) => showCloseByRankSheet(context, symbol: symbol, managed: true),
          onSetSymbolBreakevenClose: (symbol, armed, {targetProfitMoney, flatFloor, spreadMult, pctOfPrice}) =>
              notifier.setSymbolBreakevenClose(
                symbol: symbol,
                enabled: armed,
                targetProfitMoney: targetProfitMoney,
                flatFloor: flatFloor,
                spreadMult: spreadMult,
                pctOfPrice: pctOfPrice,
              ),
          symbolBreakevenCloseStatus: (symbol) => state.basketStatus?.symbolBreakevenCloseFor(symbol),
          symbolBreakevenIntent: state.symbolBreakevenIntent,
          symbolBreakevenDefaults: state.eaConfig?.symbolBreakevenDefaults,
          onSetSymbolBreakevenLock: (symbol, armed, {thresholdMoney}) =>
              notifier.setSymbolBreakevenLock(symbol: symbol, enabled: armed, thresholdMoney: thresholdMoney),
          symbolBreakevenLockStatus: (symbol) => state.basketStatus?.symbolBreakevenLockFor(symbol),
          symbolBreakevenLockIntent: state.symbolBreakevenLockIntent,
          symbolInfoForSymbol: state.symbolInfoForSymbol,
          // A PRICE distance, matching what the EA's own
          // ComputeSymbolCloseBuffer reads from live bid/ask -- not the
          // broker's integer SYMBOL_SPREAD, which some crypto/CFD symbols
          // leave stuck at 0. Falls back to spreadPoints x point when no
          // tick is cached, and to null when neither is available, which
          // makes the preview show no figure rather than a wrong one.
          spreadForSymbol: (symbol) {
            final tick = state.tickForSymbol(symbol);
            if (tick != null && tick.ask > 0 && tick.bid > 0) {
              return tick.ask - tick.bid;
            }
            final info = state.symbolInfoForSymbol(symbol);
            if (info != null && info.point > 0 && info.spreadPoints > 0) {
              return info.spreadPoints * info.point;
            }
            return null;
          },
          onQuickAddAlert: flags.showAlerts
              ? (side) =>
                    showAddAlertSheet(context, ref, initialSymbol: side.symbol, initialKind: AlertRuleKind.pnlThreshold)
              : null,
        ),
        const SizedBox(height: 10),
      ],
      if (_averagesExpanded && unmanagedPositions.isNotEmpty) ...[
        // Kept separate rather than pooled with the managed ones: their
        // provenance is different information from whether a command can
        // reach them (see the comment above `unmanagedPositions`), and
        // totalFloatingPnl excludes them everywhere else too. SL/TP and
        // breakeven-close controls DO appear here, same as on the
        // per-ticket unmanaged cards below -- gated by symbolCommandable,
        // not unconditionally omitted, since the EA's Basket Command
        // Scope can be widened to cover hand-opened trades.
        PairAveragesSection(
          currency: state.currency,
          positions: unmanagedPositions,
          title: 'Average entry per pair — hand-opened',
          enabled: connected,
          onCloseByRank: (symbol) => showCloseByRankSheet(context, symbol: symbol, managed: false),
          onModifySide: (symbol, side) => _editSideSlTp(context, ref, unmanagedPositions, symbol, side),
          onModifyTpLadder: (symbol, side) => _editTpLadder(
            context,
            ref,
            unmanagedPositions,
            symbol,
            side,
            state.basketStatus?.tpLadderFor(symbol, side),
          ),
          tpLadderStatusFor: (symbol, side) => state.basketStatus?.tpLadderFor(symbol, side),
          onSetSymbolBreakevenClose: (symbol, armed, {targetProfitMoney, flatFloor, spreadMult, pctOfPrice}) =>
              notifier.setSymbolBreakevenClose(
                symbol: symbol,
                enabled: armed,
                targetProfitMoney: targetProfitMoney,
                flatFloor: flatFloor,
                spreadMult: spreadMult,
                pctOfPrice: pctOfPrice,
              ),
          symbolBreakevenCloseStatus: (symbol) => state.basketStatus?.symbolBreakevenCloseFor(symbol),
          symbolBreakevenIntent: state.symbolBreakevenIntent,
          symbolBreakevenDefaults: state.eaConfig?.symbolBreakevenDefaults,
          onSetSymbolBreakevenLock: (symbol, armed, {thresholdMoney}) =>
              notifier.setSymbolBreakevenLock(symbol: symbol, enabled: armed, thresholdMoney: thresholdMoney),
          symbolBreakevenLockStatus: (symbol) => state.basketStatus?.symbolBreakevenLockFor(symbol),
          symbolBreakevenLockIntent: state.symbolBreakevenLockIntent,
          symbolInfoForSymbol: state.symbolInfoForSymbol,
          spreadForSymbol: (symbol) {
            final tick = state.tickForSymbol(symbol);
            if (tick != null && tick.ask > 0 && tick.bid > 0) {
              return tick.ask - tick.bid;
            }
            final info = state.symbolInfoForSymbol(symbol);
            if (info != null && info.point > 0 && info.spreadPoints > 0) {
              return info.spreadPoints * info.point;
            }
            return null;
          },
          // At least one leg on the symbol must be commandable right now
          // -- IsCommandableMagic in BasketManager.mqh -- or MODIFY_SL_TP
          // and SET_SYMBOL_BREAKEVEN_CLOSE would arm/submit and then
          // silently touch nothing.
          symbolCommandable: (symbol) =>
              unmanagedPositions.any((p) => p.symbol == symbol && (state.basketStatus?.canCommand(p) ?? false)),
          onQuickAddAlert: flags.showAlerts
              ? (side) =>
                    showAddAlertSheet(context, ref, initialSymbol: side.symbol, initialKind: AlertRuleKind.pnlThreshold)
              : null,
        ),
        const SizedBox(height: 10),
      ],
      if (_averagesExpanded && combinedOverlapPositions.isNotEmpty) ...[
        // Only for pairs where a managed AND a hand-opened leg genuinely
        // coexist (see positionsWithBothManagedAndHandOpened). The SL/TP and
        // breakeven controls stay off here: one of those commands would reach
        // a mix of legs that the EA's Basket Command Scope may only partly
        // cover. Closing is offered because CloseCombinedSheet sends the
        // exact previewed tickets (CLOSE_POSITIONS) and refuses outright when
        // any of them is out of scope, so nothing is dropped without notice.
        PairAveragesSection(
          currency: state.currency,
          positions: combinedOverlapPositions,
          title: 'Average entry per pair — combined (matching sides only)',
          enabled: connected,
          onClosePair: (symbol) => showCloseCombinedSheet(context, symbol: symbol),
          onCloseAll: () => showCloseCombinedSheet(context),
          symbolCommandable: (symbol) => combinedOverlapPositions.any(
            (p) => p.symbol == symbol && (state.basketStatus?.canCommand(p) ?? false),
          ),
          symbolInfoForSymbol: state.symbolInfoForSymbol,
          spreadForSymbol: (symbol) {
            final tick = state.tickForSymbol(symbol);
            if (tick != null && tick.ask > 0 && tick.bid > 0) {
              return tick.ask - tick.bid;
            }
            final info = state.symbolInfoForSymbol(symbol);
            if (info != null && info.point > 0 && info.spreadPoints > 0) {
              return info.spreadPoints * info.point;
            }
            return null;
          },
        ),
        const SizedBox(height: 10),
      ],
    ];

    final positionsWidgets = <Widget>[
      if (showFilterBar && filterBarOn == PositionsBlocks.positions) ...[
        _buildFilterBar(context, pendingCount: pendingOrders.length),
        const SizedBox(height: 10),
      ],
      if (state.basketStatus == null)
        // Unknown is not zero: before the first BASKET_STATUS (offline, or a
        // terminal that has not reported) this screen must not claim the
        // account is flat or invite a "first" trade.
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 24),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.hourglass_empty, size: 36, color: context.tokens.textSecondary),
                const SizedBox(height: 8),
                const Text(kPositionsNotReportedText, key: ValueKey('positions-not-reported'), textAlign: TextAlign.center),
                if (!connected) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Not connected to the bridge.',
                    style: context.text.bodySmall?.copyWith(color: context.tokens.textSecondary),
                  ),
                ],
              ],
            ),
          ),
        )
      else if (positions.isEmpty && pendingOrders.isEmpty)
        // Not a dead end: the filter bar (and its New Tranche chip) is hidden
        // while there is nothing to filter, so the way to a first trade is
        // offered right here.
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 24),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.inbox_outlined, size: 36, color: context.tokens.textSecondary),
                const SizedBox(height: 8),
                const Text('No open positions or pending orders.'),
                const SizedBox(height: 12),
                FilledButton.tonalIcon(
                  key: const ValueKey('positions-empty-open-trade'),
                  onPressed: () => ref.read(selectedTabProvider.notifier).state = kExecutionTabIndex,
                  icon: const Icon(Icons.bolt_outlined),
                  label: const Text('Open a trade'),
                ),
              ],
            ),
          ),
        )
      else if (filteredGroupKeys.isEmpty && filteredUnmanagedPositions.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 24),
          child: Center(
            child: Column(
              children: [
                Text(
                  _query.isEmpty ? 'Nothing matches this filter.' : 'Nothing matches "$_query".',
                  style: Theme.of(context).textTheme.bodyMedium,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                TextButton(onPressed: _clearFilters, child: const Text('Clear search & filter')),
              ],
            ),
          ),
        )
      else
        for (final key in filteredGroupKeys)
          PositionGroupCard(
            groupKey: key,
            positions: grouped[key] ?? const [],
            pendingOrders: pendingGrouped[key] ?? const [],
            symbolInfo: state.symbolInfoForSymbol(
              (grouped[key]?.isNotEmpty ?? false) ? grouped[key]!.first.symbol : pendingGrouped[key]!.first.symbol,
            ),
            currency: state.currency,
            collapseSignal: _collapseGeneration,
            initiallyExpanded: _flatView || positionsSize == BlockSize.large,
            onClose: notifier.closePosition,
            onModify: notifier.modifySlTp,
            runnerIsolationArmed: state.runnerIsolationOrderIds.contains(key),
            onSetRunnerIsolation: (orderId, enabled) => notifier.setRunnerIsolation(orderId: orderId, enabled: enabled),
            letItRunArmed: state.letItRunOrderIds.contains(key),
            // SET_GRID_RUN_MODE always carries both flags, so each switch
            // passes the OTHER one's current value through unchanged.
            // "Let it run" used to send its own value as `trailingStop`,
            // which armed the ATR trail as an invisible side effect --
            // the trail would then re-price the grid's stops every few
            // seconds with nothing in the UI saying so, and no way off.
            onSetLetItRun: (orderId, letItRun) => notifier.setGridRunMode(
              orderId: orderId,
              letItRun: letItRun,
              trailingStop: state.trailingOrderIds.contains(orderId),
            ),
            trailingArmed: state.trailingOrderIds.contains(key),
            onSetTrailing: (orderId, enabled) => notifier.setGridRunMode(
              orderId: orderId,
              letItRun: state.letItRunOrderIds.contains(orderId),
              trailingStop: enabled,
            ),
            onScaleIn: (symbol, side, volume, stopLoss) => notifier.submitOrder(
              symbol: symbol,
              side: side,
              volume: volume,
              stopLoss: stopLoss,
              comment: 'scale-in',
            ),
            onResetZone: (orderId) => notifier.resetZone(ResetZonePayload(orderId: orderId)),
            onModifyGrid: notifier.modifyGrid,
            onCancelPendingOrder: notifier.cancelPendingOrder,
            onModifyPendingOrder: notifier.modifyPendingOrder,
            // The group spans the whole symbol + side, not just this card's
            // deploy -- the line says so by quoting the group's own figures.
            reversalGroup: (grouped[key]?.isNotEmpty ?? false)
                ? state.basketStatus?.reversalGroupFor(grouped[key]!.first.symbol, grouped[key]!.first.direction)
                : null,
            rescueForTicket: state.rescueForTicket,
            canHedge: state.canHedge,
            hedgeUnavailableReason: hedgeUnavailableReasonFor(state.marginMode),
            showRescue: flags.showRescueHedge,
            enabled: connected,
            onArmRescue: (ticket, target, hedgeSl, deleverage) => notifier.armRescue(
              ticket: ticket,
              netTargetMoney: target,
              hedgeSlDistance: hedgeSl,
              deleverage: deleverage ? true : null,
            ),
            onEndRescue: (ticket, mode) => notifier.endRescue(ticket: ticket, mode: mode),
            eaRescueConfig: state.eaConfig?.effective,
            lastRescueRejection: state.lastRescueRejection,
            lastRescueEnded: state.lastRescueEnded,
            gridZoneStatus: state.gridZoneForDeploy(key),
            onOpenCloseAtProfit: (symbol) =>
                _openCloseAtProfitSheet(context, managedPositions, symbol, commandable: true),
            onOpenLockSlBe: (symbol) => _openLockSlBeSheet(context, symbol, commandable: true),
          ),
    ];

    final handOpenedSlivers = <Widget>[
      if (showFilterBar && filterBarOn == PositionsBlocks.handOpened)
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
          sliver: SliverToBoxAdapter(child: _buildFilterBar(context, pendingCount: pendingOrders.length)),
        ),
      // Split from the SliverList above so a big hand-opened count only
      // costs what is actually on screen: SliverList.builder asks for an
      // UnmanagedPositionCard on demand as the user scrolls, rather than
      // building all of them up front on every BASKET_STATUS tick like
      // the eager list above does (see the comment on CustomScrollView).
      if (filteredUnmanagedPositions.isNotEmpty)
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          sliver: SliverList(
            delegate: SliverChildListDelegate([
              UnmanagedSectionHeader(
                count: filteredUnmanagedPositions.length,
                truncated: state.basketStatus?.unmanagedTruncated ?? false,
                // Scoped to what search/filter actually leaves visible below --
                // "Hedge All" must never act on a position the filter is
                // currently hiding from view.
                eligiblePositions: filteredUnmanagedPositions
                    .where((p) => p.isHandOpened && state.rescueForTicket(p.ticket) == null)
                    .toList(),
                canHedge: state.canHedge,
                hedgeUnavailableReason: hedgeUnavailableReasonFor(state.marginMode),
                showRescue: flags.showRescueHedge,
                enabled: connected,
                onHedgeAll: (tickets) => notifier.armAllRescues(tickets: tickets),
                maxLossMoney: state.eaConfig?.effective.maxLossMoney,
              ),
            ]),
          ),
        ),
      if (filteredUnmanagedPositions.isNotEmpty)
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          sliver: SliverList.builder(
            itemCount: unmanagedItems.length,
            itemBuilder: (context, index) {
              final item = unmanagedItems[index];
              if (item is String) {
                final bucket = unmanagedBuckets[item]!;
                return UnmanagedBucketHeader(
                  key: ValueKey('unmanaged-bucket-$item'),
                  positions: bucket,
                  currency: state.currency,
                  expanded: query.isNotEmpty || bucketsOpenByDefault != _expandedUnmanaged.contains(item),
                  hedgedCount: bucket.where((p) => state.rescueForTicket(p.ticket) != null).length,
                  onTap: () => setState(() {
                    if (!_expandedUnmanaged.remove(item)) {
                      _expandedUnmanaged.add(item);
                    }
                  }),
                );
              }
              final position = item as BasketPosition;
              return UnmanagedPositionCard(
                position: position,
                rescue: state.rescueForTicket(position.ticket),
                profitCycle: state.profitCycleForTicket(position.ticket),
                canHedge: state.canHedge,
                hedgeUnavailableReason: hedgeUnavailableReasonFor(state.marginMode),
                showRescue: flags.showRescueHedge,
                showProfitCycle: flags.showProfitCycle,
                enabled: connected,
                // Asked of the status frame, not inferred from isManaged: the
                // EA is the only authority on which magics its commands reach.
                commandable: state.basketStatus?.canCommand(position) ?? false,
                showPipsFields: flags.showPipsFields,
                onClose: notifier.closePosition,
                onModify: notifier.modifySlTp,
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
                onStartProfitCycle: (ticket, symbol) => notifier.startProfitCycle(ticket: ticket, symbol: symbol),
                onStopProfitCycle: (ticket) => notifier.stopProfitCycle(ticket: ticket),
                eaRescueConfig: state.eaConfig?.effective,
                lastRescueRejection: state.lastRescueRejection,
                lastRescueEnded: state.lastRescueEnded,
                lastProfitCycleRejection: state.lastProfitCycleRejection,
                lastProfitCycleEnded: state.lastProfitCycleEnded,
                symbolInfo: state.symbolInfoForSymbol(position.symbol),
                manualRiskGroup: state.basketStatus?.manualRiskGroupFor(position.symbol, position.direction),
                manualTpGroup: state.basketStatus?.manualTpGroupFor(position.symbol, position.direction),
                netExposure: state.basketStatus?.netExposureFor(position.symbol),
                currency: state.currency,
                onNewTranche: () => _scaleInFromUnmanaged(context, ref, position),
                onOpenCloseAtProfit: () => _openCloseAtProfitSheet(
                  context,
                  unmanagedPositions,
                  position.symbol,
                  commandable: state.basketStatus?.canCommand(position) ?? false,
                ),
                onOpenLockSlBe: () => _openLockSlBeSheet(
                  context,
                  position.symbol,
                  commandable: state.basketStatus?.canCommand(position) ?? false,
                ),
              );
            },
          ),
        ),
    ];

    final builders = <String, BlockBuilder>{
      PositionsBlocks.summary: (_, size) => BlockContent.box(
        PositionsSummaryTile(
          positions: positions,
          pendingCount: pendingOrders.length,
          currency: state.currency,
          compact: size == BlockSize.small,
          identity: state.selectedAccountId,
        ),
      ),
      PositionsBlocks.exposure: (_, size) => positions.isEmpty ? null : BlockContent.box(exposureStrip),
      // Parked grids and refused commands. A dormant grid has no positions
      // and no pending orders, so this block is the only place it shows.
      PositionsBlocks.alerts: (_, size) =>
          alertWidgets.isEmpty ? null : BlockContent.box(Column(children: alertWidgets)),
      PositionsBlocks.emergency: (_, size) => !flags.showEmergencyNukeButtons
          ? null
          : BlockContent.box(
              PanelToggleHeader(
                accent: context.tokens.negative,
                icon: Icons.warning_amber_rounded,
                title: 'Emergency',
                collapsedHint: '5 actions',
                expanded: _emergencyExpanded,
                onTap: () => setState(() => _emergencyExpanded = !_emergencyExpanded),
              ),
              detail: _emergencyExpanded
                  ? EmergencyPanel(
                      expanded: true,
                      connected: connected,
                      lockoutActive: state.emergencyHalt != null,
                      basketScope: basketScope,
                      onCloseAll: notifier.closeAllPositions,
                      onNukeAll: notifier.nukeAll,
                      onReverseAll: notifier.reverseAllPositions,
                      onPanicBreakeven: notifier.panicBreakeven,
                      onResetSafetyLockout: notifier.resetSafetyLockout,
                      lastLockoutReset: state.lastLockoutReset,
                    )
                  : null,
            ),
      PositionsBlocks.basket: (_, size) => !flags.showEmergencyNukeButtons
          ? null
          : BlockContent.box(
              PanelToggleHeader(
                accent: context.tokens.brand,
                icon: Icons.tune,
                title: 'Basket',
                collapsedHint: state.basketTargetEnabled
                    ? 'Target armed +${state.basketTargetMoney?.toStringAsFixed(0) ?? '?'}'
                    : '3 controls',
                expanded: _basketExpanded,
                onTap: () => setState(() => _basketExpanded = !_basketExpanded),
              ),
              detail: _basketExpanded ? _basketPanel(context, state, notifier, connected, basketScope) : null,
            ),
      PositionsBlocks.averages: (_, size) =>
          averagesWidgets.isEmpty ? null : BlockContent.box(Column(children: averagesWidgets)),
      PositionsBlocks.positions: (_, size) =>
          BlockContent.box(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: positionsWidgets)),
      PositionsBlocks.handOpened: (_, size) =>
          handOpenedSlivers.isEmpty ? null : BlockContent.slivers(handOpenedSlivers),
    };

    return SafeArea(
      // CustomScrollView + slivers rather than one flat ListView: everything
      // but the hand-opened cards is bounded by grid/order counts an account
      // can only grow so large, but InpMaxUnmanagedReported alone can put
      // hundreds of unmanaged cards on screen, and a plain ListView builds
      // every child eagerly on every BASKET_STATUS tick (every second). The
      // hand-opened block therefore contributes lazy slivers of its own;
      // every other block is a box, and the blocks are arranged -- ordered,
      // sized, shown or hidden -- by the trader (see positions_blocks.dart).
      // Resumes at the same scroll offset after a tab hop.
      child: RememberedScroll(
        id: 'positions',
        builder: (context, controller) => CustomScrollView(
          controller: controller,
          slivers: [
            const SliverToBoxAdapter(
              child: ExpTabHeader(ExpTab.positions, padding: EdgeInsets.fromLTRB(12, 12, 12, 0)),
            ),
            ...buildBlockSlivers(
              context: context,
              layout: layout,
              builders: builders,
              padding: const EdgeInsets.all(12),
              gap: 10,
            ),
          ],
        ),
      ),
    );
  }

  /// Basket Control's body -- standing rules and account-wide SL/TP.
  Widget _basketPanel(
    BuildContext context,
    DashboardState state,
    DashboardNotifier notifier,
    bool connected,
    BasketCommandScope basketScope,
  ) {
    return _accentPanel(
      context,
      accent: context.tokens.brand,
      child: EmergencyActionsPanel(
        connected: connected,
        basketScope: basketScope,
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
        onModifyAccountSlTp: (mode, sl, tp) => notifier.modifySlTp(ModifySlTpPayload(mode: mode, sl: sl, tp: tp)),
      ),
    );
  }

  /// Same fill/border derivation `ColorAccentExpansionPanel` uses, so Basket
  /// Control's body reads as the same family of card once expanded --
  /// without pulling in `ExpansionTile`, whose header this replaced.
  Widget _accentPanel(BuildContext context, {required Color accent, required Widget child}) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final isDark = theme.brightness == Brightness.dark;
    final panelFill = isDark ? tokens.surfaceRaised : tokens.fillOf(accent);
    return Container(
      decoration: BoxDecoration(
        color: panelFill,
        border: Border.all(color: tokens.strokeOf(accent)),
        borderRadius: context.shape.chipRadius,
      ),
      padding: const EdgeInsets.all(16),
      child: child,
    );
  }

  void _clearFilters() {
    _searchController.clear();
    setState(() {
      _query = '';
      _filter = _PositionsFilter.all;
    });
  }

  /// Search (icon that expands into a field) + All/Open/Pending/Unmanaged
  /// filter chips + New Tranche + grid/layout toggle + sort + "Collapse all".
  Widget _buildFilterBar(BuildContext context, {int pendingCount = 0}) {
    final searching = _query.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_searchExpanded)
          TextField(
            controller: _searchController,
            focusNode: _searchFocus,
            onChanged: (value) => setState(() => _query = value),
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: 'Search symbol, ticket, or tranche',
              prefixIcon: const Icon(Icons.search),
              isDense: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              suffixIcon: IconButton(
                icon: const Icon(Icons.clear),
                tooltip: searching ? 'Clear search' : 'Close search',
                onPressed: () {
                  _searchController.clear();
                  setState(() {
                    _query = '';
                    _searchExpanded = false;
                  });
                },
              ),
            ),
          ),
        if (_searchExpanded) const SizedBox(height: 8),
        Row(
          children: [
            if (!_searchExpanded)
              IconButton(
                icon: const Icon(Icons.search),
                tooltip: 'Search symbol, ticket, or tranche',
                onPressed: () {
                  setState(() => _searchExpanded = true);
                  // The field only exists from the next frame on.
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted) _searchFocus.requestFocus();
                  });
                },
              ),
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final option in _PositionsFilter.values) ...[
                      _FilterChip(
                        label: _filterLabel(option, pendingCount: pendingCount),
                        selected: _filter == option,
                        // Only "All" gets the checkmark -- it's the resting
                        // state, so a check reads as "showing everything"
                        // rather than one more chip among equals.
                        showCheckmark: option == _PositionsFilter.all,
                        onSelected: () => setState(() => _filter = option),
                        // Any OTHER active filter can be dismissed straight
                        // back to All with its own "x" -- All itself has
                        // nothing to dismiss to.
                        onDismissed: option == _PositionsFilter.all
                            ? null
                            : () => setState(() => _filter = _PositionsFilter.all),
                      ),
                      const SizedBox(width: 6),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(width: 4),
            ActionChip(
              avatar: const Icon(Icons.add, size: 16),
              label: const Text('New Tranche'),
              onPressed: () => ref.read(selectedTabProvider.notifier).state = kExecutionTabIndex,
            ),
            IconButton(
              icon: Icon(_flatView ? Icons.view_agenda_outlined : Icons.grid_view_outlined),
              tooltip: _flatView ? 'Collapse groups by default' : 'Expand groups by default',
              onPressed: () => setState(() => _flatView = !_flatView),
            ),
            IconButton(icon: const Icon(Icons.tune), tooltip: 'Sort', onPressed: () => _showSortSheet(context)),
            IconButton(
              icon: const Icon(Icons.unfold_less),
              tooltip: 'Collapse all groups',
              onPressed: () => setState(() {
                _collapseGeneration++;
                _expandedUnmanaged.clear();
              }),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _showSortSheet(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: RadioGroup<_SortMode>(
          groupValue: _sortMode,
          onChanged: (mode) {
            setState(() => _sortMode = mode!);
            Navigator.of(sheetContext).pop();
          },
          child: const Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              RadioListTile<_SortMode>(title: Text('Symbol'), value: _SortMode.symbol),
              RadioListTile<_SortMode>(title: Text('P&L, highest first'), value: _SortMode.pnl),
            ],
          ),
        ),
      ),
    );
  }

  /// The Pending chip carries the resting-order count, so the number of
  /// orders waiting at the broker is one glance (and one tap) away.
  String _filterLabel(_PositionsFilter filter, {int pendingCount = 0}) {
    switch (filter) {
      case _PositionsFilter.all:
        return 'All';
      case _PositionsFilter.open:
        return 'Open';
      case _PositionsFilter.pending:
        return pendingCount > 0 ? 'Pending · $pendingCount' : 'Pending';
      case _PositionsFilter.unmanaged:
        return 'Unmanaged';
    }
  }
}

/// A [FilterChip] that optionally shows a checkmark when selected (mirroring
/// [ChoiceChip]'s look) and optionally offers a delete "x" once selected.
/// [PositionsTab]'s filter row uses the checkmark for "All" and the dismiss
/// for whichever other filter is active, matching the reference mock.
class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.label,
    required this.selected,
    required this.onSelected,
    this.showCheckmark = false,
    this.onDismissed,
  });

  final String label;
  final bool selected;
  final VoidCallback onSelected;
  final bool showCheckmark;
  final VoidCallback? onDismissed;

  @override
  Widget build(BuildContext context) {
    return FilterChip(
      label: Text(label),
      selected: selected,
      showCheckmark: showCheckmark,
      onSelected: (_) => onSelected(),
      onDeleted: selected ? onDismissed : null,
      deleteIcon: const Icon(Icons.close, size: 18),
    );
  }
}

/// Groups hand-opened positions by symbol and side. A position of unknown
/// side (an EA older than `direction`) gets its own '?' bucket rather than
/// being guessed into one.
String _unmanagedBucketKey(BasketPosition p) {
  final side = switch (p.direction) {
    OrderSide.buy => 'BUY',
    OrderSide.sell => 'SELL',
    null => '?',
  };
  return '${p.symbol}|$side';
}
