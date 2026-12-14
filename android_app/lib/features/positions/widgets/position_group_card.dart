import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/utils/display_labels.dart';
import '../../../core/utils/format_money.dart';
import '../../../core/models/basket_status.dart';
import '../../../core/models/ea_config.dart';
import '../../../core/models/execute_order.dart';
import '../../../core/models/grid_zone_status.dart';
import '../../../core/models/modify_grid.dart';
import '../../../core/models/modify_pending_order.dart';
import '../../../core/models/modify_sl_tp.dart';
import '../../../core/models/rescue_ended.dart';
import '../../../core/models/rescue_hedge.dart';
import '../../../core/models/rescue_status.dart';
import '../../../core/models/symbol_info.dart';
import '../../../core/feedback/app_haptics.dart';
import '../../../core/settings/feature_flags_providers.dart';
import '../../../core/utils/group_exposure_calculator.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/theme_context.dart';
import '../../../widgets/confirm_destructive_action.dart';
import '../../../widgets/live_flash.dart';
import '../../../widgets/view_memory.dart';
import '../../activity/screens/tradingview_chart_screen.dart';
import '../../dashboard/widgets/feature_info_icon.dart';
import 'position_card.dart';
import 'rescue_arm_dialog.dart';
import 'rescue_panel.dart';
import 'sheets/edit_sheet_row.dart';
import 'sheets/modify_grid_sheet.dart';
import 'sheets/pending_order_sheet.dart';
import 'sheets/modify_sl_tp_sheet.dart';
import 'sheets/scale_in_sheet.dart';
import '../../../core/utils/price_format.dart';

/// A colorful, collapsed-by-default [ExpansionTile] wrapper for a secondary
/// control panel (Basket Control, Grid Controls, ...) -- keeps the screen
/// uncluttered while still color-coding each panel's purpose at a glance.
class ColorAccentExpansionPanel extends StatelessWidget {
  const ColorAccentExpansionPanel({
    super.key,
    required this.accent,
    required this.icon,
    required this.title,
    required this.child,
    this.subtitle,
  });

  /// Token-driven accent -- see `CollapsibleSectionCard`, which this panel
  /// mirrors, for the same fill/border derivation via `AppTokens.fillOf`/
  /// `strokeOf` instead of a `MaterialColor`'s fixed shade ladder.
  final Color accent;
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final isDark = theme.brightness == Brightness.dark;
    // Dark mode gets a dark surface card with the accent reserved for the
    // icon/title/border -- never as a light pastel fill, which glares
    // badly against a dark surface screen.
    final panelFill = isDark ? tokens.surfaceRaised : tokens.fillOf(accent);
    return Theme(
      data: theme.copyWith(dividerColor: AppColors.transparent),
      // Material, not a coloured DecoratedBox: ListTile paints its ink
      // splashes on the nearest Material, which the fill would otherwise hide.
      child: Material(
        color: panelFill,
        shape: RoundedRectangleBorder(
          side: BorderSide(color: tokens.strokeOf(accent)),
          borderRadius: BorderRadius.circular(12),
        ),
        clipBehavior: Clip.antiAlias,
        child: ExpansionTile(
          leading: Icon(icon, color: accent),
          iconColor: accent,
          collapsedIconColor: accent,
          title: Text(
            title,
            style: theme.textTheme.titleSmall?.copyWith(color: accent, fontWeight: FontWeight.bold),
          ),
          subtitle: subtitle != null
              ? Text(subtitle!, style: theme.textTheme.bodySmall?.copyWith(color: accent))
              : null,
          children: [Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 16), child: child)],
        ),
      ),
    );
  }
}

class PositionGroupCard extends StatelessWidget {
  const PositionGroupCard({
    super.key,
    required this.groupKey,
    required this.positions,
    required this.pendingOrders,
    required this.symbolInfo,
    this.currency,
    required this.onClose,
    required this.onModify,
    required this.runnerIsolationArmed,
    required this.onSetRunnerIsolation,
    required this.letItRunArmed,
    required this.onSetLetItRun,
    required this.trailingArmed,
    required this.onSetTrailing,
    required this.onScaleIn,
    required this.onResetZone,
    required this.onModifyGrid,
    required this.rescueForTicket,
    required this.canHedge,
    required this.hedgeUnavailableReason,
    required this.showRescue,
    required this.enabled,
    required this.onArmRescue,
    required this.onEndRescue,
    this.collapseSignal = 0,
    this.initiallyExpanded = false,
    this.eaRescueConfig,
    this.lastRescueRejection,
    this.lastRescueEnded,
    this.gridZoneStatus,
    this.onOpenCloseAtProfit,
    this.onOpenLockSlBe,
    this.onCancelPendingOrder,
    this.onModifyPendingOrder,
    this.reversalGroup,
  });

  /// Close on Reversal's view of this card's symbol + side, when the guard is
  /// on and watching it. Shown as one status line; null hides it.
  final ReversalGroupStatus? reversalGroup;

  final String groupKey;

  /// Per-order pending actions (CANCEL_PENDING_ORDER / MODIFY_PENDING_ORDER).
  /// Null leaves resting rows read-only, as they were before these existed.
  final bool Function(int ticket)? onCancelPendingOrder;
  final bool Function(ModifyPendingOrderPayload payload)? onModifyPendingOrder;

  /// Bumped by the Positions tab's "Collapse all" action. The tile is keyed
  /// off this value (see [build]), so a change retires the old
  /// [ExpansionTile] state and rebuilds one that starts collapsed --
  /// exactly the trick [CollapsibleSectionCard.forceExpanded] uses in
  /// reverse. Leaves every card free to be expanded again individually
  /// afterwards: this only ever forces closed at the moment it changes.
  final int collapseSignal;

  /// Whether this card's `ExpansionTile` should start open -- the Positions
  /// tab's grid/layout toggle folds this into [collapseSignal]'s key below so
  /// flipping it actually rebuilds the tile with the new value rather than
  /// leaving an already-built one at whatever state the trader left it in.
  final bool initiallyExpanded;

  /// This group's filled legs. May be empty: a grid whose legs are all still
  /// resting has a card built entirely from [pendingOrders].
  final List<BasketPosition> positions;

  /// This group's working orders -- the legs waiting at the broker.
  final List<PendingOrder> pendingOrders;

  /// Tick meta for this group's symbol, needed to turn SL/TP price
  /// distances into a money exposure total. Null when the symbol hasn't
  /// streamed yet -- the exposure line is simply omitted in that case.
  final SymbolInfo? symbolInfo;

  /// Account currency, threaded from the Positions tab -- this card is a
  /// StatelessWidget with no provider access of its own.
  final String? currency;

  final ValueChanged<int> onClose;
  final bool Function(ModifySlTpPayload) onModify;
  final bool runnerIsolationArmed;
  final void Function(String orderId, bool enabled) onSetRunnerIsolation;

  /// Whether this app last asked for "Let it run" on this grid. Optimistic,
  /// like [runnerIsolationArmed] -- see [AccountSnapshot.letItRunOrderIds].
  final bool letItRunArmed;
  final void Function(String orderId, bool letItRun) onSetLetItRun;

  /// Whether this app last armed the Chandelier ATR trail on this grid --
  /// via this switch OR via the deploy form's own `trailingStop` flag.
  /// Optimistic, like [letItRunArmed]; see [AccountSnapshot.trailingOrderIds].
  final bool trailingArmed;
  final void Function(String orderId, bool enabled) onSetTrailing;
  final void Function(String symbol, OrderSide side, double volume, double stopLoss) onScaleIn;
  final void Function(String orderId) onResetZone;
  final bool Function(ModifyGridPayload) onModifyGrid;

  /// A tranche leg is EA-managed, so a Rescue affordance is only ever
  /// offered on one when the EA has opted into adopting its own app-opened
  /// tranche positions (InpRescueAdoptOwnTranche) -- see
  /// [BasketPosition.isHedgeable], which this row checks per-position.
  final RescueEntry? Function(int ticket) rescueForTicket;
  final bool canHedge;
  final String hedgeUnavailableReason;
  final bool showRescue;
  final bool enabled;
  final void Function(int ticket, double netTargetMoney, double? hedgeSlDistance, bool deleverage)
      onArmRescue;
  final void Function(int ticket, RescueMode mode) onEndRescue;

  /// The EA's live Rescue Hedge tuning, or null until it has reported one.
  /// Feeds the hedges-opened ceiling shown on a running rescue and the
  /// abort limit stated before arming one -- see
  /// docs/PROFIT_CYCLE_ZONE_RESCUE_USABILITY_PLAN.md Part 4b.
  final EaRescueConfigValues? eaRescueConfig;

  /// The most recent rescue refusal on this account, shown on whichever
  /// tranche leg its ticket matches -- see the plan's Part 4a.
  final RescueRejectedPayload? lastRescueRejection;

  /// The most recent rescue on this account that ENDED, shown on whichever
  /// tranche leg its ticket matches and has no rescue currently running.
  final RescueEndedPayload? lastRescueEnded;

  /// This grid's Zone Exhaustion Guard state (GRID_ZONE_STATUS), or null
  /// before the first broadcast naming it has arrived. Drives the "N of M
  /// levels exhausted" summary and gates the Reset Zone button -- see the
  /// plan's Part 3.
  final GridZoneDeployStatus? gridZoneStatus;

  /// Opens the shared "Close at profit" / "Move SL to breakeven" sheets
  /// (`pair_averages_section.dart`'s `showBreakevenControlSheet`, wrapping
  /// its Close at profit / Move SL to breakeven controls), scoped to this
  /// group's symbol. Null
  /// disables the corresponding button on every [TranchePositionRow] in this
  /// group -- the Positions tab wires these from the same account-level
  /// state `PairAveragesSection` already uses.
  final void Function(String symbol)? onOpenCloseAtProfit;
  final void Function(String symbol)? onOpenLockSlBe;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final totalPnl = positions.fold<double>(0, (sum, p) => sum + p.floatingPnl);
    final pnlColor = context.tokens.pnl(totalPnl);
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
    final directionColor = direction == OrderSide.sell ? context.tokens.negative : context.tokens.positive;
    final restingLegs = pendingOrders.toList()
      ..sort((a, b) {
        final byLevel = (a.level ?? 1 << 30).compareTo(b.level ?? 1 << 30);
        return byLevel != 0 ? byLevel : a.price.compareTo(b.price);
      });
    // Empty until the first GRID_ZONE_STATUS naming this deploy arrives, and
    // always empty for a tranche (non-grid) group -- Zone Exhaustion Guard is
    // a Strategy X concept only.
    final zoneLevels =
        isGridGroup ? (gridZoneStatus?.levels ?? const <GridLevelZoneState>[]) : const <GridLevelZoneState>[];
    final exhaustedCount = gridZoneStatus?.exhaustedCount ?? 0;

    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      clipBehavior: Clip.antiAlias,
      // Direction stripe: quick visual scan of BUY (positive) vs SELL (negative)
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
          key: ValueKey('group-$groupKey-$collapseSignal-$initiallyExpanded'),
          // An opened group stays open across a tab hop (widgets/
          // view_memory.dart). The memory is keyed like the tile, so
          // "Collapse all" and the layout toggle still start it fresh.
          initiallyExpanded:
              rememberedExpansion(context, 'group:$groupKey:$collapseSignal:$initiallyExpanded') ?? initiallyExpanded,
          onExpansionChanged: (open) =>
              rememberExpansion(context, 'group:$groupKey:$collapseSignal:$initiallyExpanded', open),
          dense: true,
          tilePadding: const EdgeInsets.symmetric(horizontal: 12),
          childrenPadding: EdgeInsets.zero,
          title: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  '$symbol · ${shortGroupLabel(groupKey)}',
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
              if (positions.isNotEmpty) PnlBadge(value: totalPnl, color: pnlColor, identity: groupKey),
            ],
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_groupSubtitle(), style: theme.textTheme.bodySmall),
              if (_exposureSummary(context) case final summary?)
                Padding(padding: const EdgeInsets.only(top: 4), child: summary),
            ],
          ),
          children: [
            if (isGridGroup)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                child: ColorAccentExpansionPanel(
                  accent: context.tokens.brand,
                  icon: Icons.grid_view,
                  title: 'Grid Controls',
                  subtitle: 'Let it run · Trailing stop · Runner Isolation · Reset Zone',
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
                              title: 'Let it run (give-back lock off)',
                              explanation:
                                  'A Scalp Grid cycle normally has two exits: its profit target, and a '
                                  'give-back lock that banks whatever is left once the grid hands back '
                                  'a set percentage of its best moment. On a small cycle the lock '
                                  'fires first and often -- that is what closes a grid "early" for a '
                                  'few dollars when nothing hit SL or TP.\n\n'
                                  'Switching this on suspends the give-back lock for THIS grid only, '
                                  'so the cycle runs on to its profit target or its outer stop loss.\n\n'
                                  'This used to arm the trailing stop as a side effect, which meant a '
                                  'grid could start moving its own stops without that being obvious. '
                                  'The trailing stop is now its own switch below -- turn it on '
                                  'separately if you want a moving stop instead of a fixed one.\n\n'
                                  'It stays set across cycles until you switch it back off, which '
                                  'restores your original give-back percentage.\n\n'
                                  'Optimistic: nothing reports this back from the EA, so the switch '
                                  'shows what this phone last asked for. Check the Experts tab to '
                                  'confirm.',
                              example:
                                  'Balance 10,000, target 0.25% (\$25), give-back arm 0.15% (\$15) / 40%:\n'
                                  'Peak \$17 -> lock armed -> price slips -> closed at \$7.50\n'
                                  '-> With Let it run: no give-back close. Runs to \$25 or the outer SL.',
                            ),
                          ],
                        ),
                        subtitle: const Text(
                          'Stop banking small give-backs on this grid; run to the target or the outer SL',
                        ),
                      ),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        value: trailingArmed,
                        onChanged: (enabled) => _confirmTrailing(context, rawOrderId, enabled),
                        title: Row(
                          children: [
                            const Text('Trailing stop'),
                            const SizedBox(width: 6),
                            const FeatureInfoIcon(
                              title: 'Trailing stop (Chandelier ATR)',
                              explanation:
                                  'Gives every open leg of this grid a stop that follows price and '
                                  'only ever tightens, placed a multiple of ATR back from the best '
                                  'price the move has reached. Armed for the whole grid, so legs start '
                                  'trailing as they fill -- it does not wait for the full ladder.\n\n'
                                  'Switching it OFF stops further tightening and leaves every leg on '
                                  'exactly the stop it already has. It never widens a stop back out: '
                                  'if you want a stop moved out, edit it directly.\n\n'
                                  'This is what moves a grid\'s stops away from the outer SL you set '
                                  'at deploy. If you have seen legs of the same grid sitting on '
                                  'different stops, this is usually why.\n\n'
                                  'Optimistic: nothing reports it back from the EA, so the switch '
                                  'shows what this phone last asked for, and it resets if you restart '
                                  'the app.',
                              example:
                                  'BUY grid, ATR 200 pts, multiplier 3:\n'
                                  'Price peaks 63,400 -> stop trails to 62,800.\n'
                                  'Price falls back to 63,100 -> stop STAYS at 62,800.',
                            ),
                          ],
                        ),
                        subtitle: const Text(
                          'Let the EA tighten this grid\'s stops as price moves in your favour',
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
                        subtitle: Text(
                          zoneLevels.isEmpty
                              ? 'Clear this grid\'s exhausted levels and re-arm fresh orders at each'
                              : '$exhaustedCount of ${zoneLevels.length} level(s) exhausted',
                        ),
                        // Disabled and RELABELLED rather than hidden when
                        // nothing is exhausted, so the reason is visible
                        // where the action would have been rather than
                        // being silently absent -- same pattern
                        // unmanaged_position_card.dart's Rescue button uses
                        // on a netting/exchange account.
                        trailing: exhaustedCount > 0
                            ? OutlinedButton(
                                onPressed: () => _confirmResetZone(context, rawOrderId, symbol),
                                child: const Text('Reset'),
                              )
                            : Tooltip(
                                message: zoneLevels.isEmpty
                                    ? 'Waiting for the EA to report this grid\'s zone state'
                                    : 'No levels are exhausted right now',
                                child: const OutlinedButton(
                                  onPressed: null,
                                  child: Text('Reset N/A'),
                                ),
                              ),
                      ),
                      if (zoneLevels.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                          child: Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final level in zoneLevels)
                                Chip(
                                  visualDensity: VisualDensity.compact,
                                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                  label: Text('L${level.levelId}: ${level.rearmCount}/${level.maxRearms}'),
                                  backgroundColor: level.isExhausted
                                      ? theme.colorScheme.errorContainer.withValues(alpha: 0.4)
                                      : null,
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            for (final position in positions)
              TranchePositionRow(
                position: position,
                onClose: onClose,
                onModify: onModify,
                rescue: rescueForTicket(position.ticket),
                canHedge: canHedge,
                hedgeUnavailableReason: hedgeUnavailableReason,
                showRescue: showRescue,
                enabled: enabled,
                onArmRescue: onArmRescue,
                onEndRescue: onEndRescue,
                eaRescueConfig: eaRescueConfig,
                lastRescueRejection: lastRescueRejection,
                lastRescueEnded: lastRescueEnded,
                symbolInfo: symbolInfo,
                currency: currency,
                onNewTranche: (direction != null && positions.isNotEmpty)
                    ? () => _showScaleInSheet(context)
                    : null,
                onOpenCloseAtProfit: onOpenCloseAtProfit == null
                    ? null
                    : () => onOpenCloseAtProfit!(position.symbol),
                onOpenLockSlBe: onOpenLockSlBe == null
                    ? null
                    : () => onOpenLockSlBe!(position.symbol),
              ),
            if (reversalGroup != null && positions.isNotEmpty)
              Padding(
                key: const ValueKey('reversal-status-line'),
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 2),
                child: Row(
                  children: [
                    Icon(
                      Icons.undo,
                      size: 14,
                      color: reversalGroup!.armed ? context.tokens.positive : theme.colorScheme.outline,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        reversalGroup!.armed
                            ? 'Close on reversal armed · peak ${formatMoney(reversalGroup!.peakMoney, currency)}'
                                ' · closes at ≤ ${formatMoney(reversalGroup!.closeAtMoney, currency)}'
                            : 'Close on reversal watching · net ${formatMoney(reversalGroup!.netMoney, currency)}',
                        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
                      ),
                    ),
                  ],
                ),
              ),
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
              for (final order in restingLegs)
                PendingOrderRow(
                  order: order,
                  onTap: enabled && onModifyPendingOrder != null ? () => _openPendingOrderSheet(context, order) : null,
                ),
            ],
          ],
        ),
      ),
    );
  }

  /// Opens [PendingOrderSheet] for one resting order and sends what it
  /// resolves to. Cancel goes through [confirmDestructiveAction] with the
  /// order's size and entry named, like every other control that cancels.
  Future<void> _openPendingOrderSheet(BuildContext context, PendingOrder order) async {
    final result = await showModalBottomSheet<PendingOrderSheetResult>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => PendingOrderSheet(order: order, symbolInfo: symbolInfo, currency: currency),
    );
    if (result == null || !context.mounted) return;
    if (result.cancel) {
      final digits = symbolInfo?.digits ?? guessPriceDigits(order.price);
      final confirmed = await confirmDestructiveAction(
        context,
        title: 'Cancel pending order',
        body: 'Cancels #${order.ticket}: ${order.type?.label ?? 'pending'} ${order.volume.toStringAsFixed(2)} lots '
            '${order.symbol} at ${order.price.toStringAsFixed(digits)}. It will not fill.',
        confirmLabel: 'Cancel order',
      );
      if (confirmed) onCancelPendingOrder?.call(order.ticket);
      return;
    }
    final modify = result.modify;
    if (modify != null) onModifyPendingOrder?.call(modify);
  }

  /// "2 tranche(s) open · 3 pending", dropping whichever half is zero.
  String _groupSubtitle() {
    final parts = <String>[
      if (positions.isNotEmpty) '${positions.length} tranche(s) open',
      if (pendingOrders.isNotEmpty) '${pendingOrders.length} pending',
    ];
    return parts.join(' · ');
  }

  /// "SL $420.00 · +$180.00 pending   TP $650.00 · +$300.00 pending" -- what
  /// this group loses if every SL fires and what it gains if every TP fires,
  /// each split into what's already open and what pending legs would add.
  /// Color-coded (SL in the negative token, TP in the positive one) and
  /// bold, matching the weight of the tile's own title, rather than a plain
  /// caption -- a figure a trader is meant to actually read at a glance, not
  /// a footnote. Null when the symbol's tick meta hasn't streamed yet, or
  /// when nothing in the group has an SL or TP set at all.
  Widget? _exposureSummary(BuildContext context) {
    final info = symbolInfo;
    if (info == null) return null;
    final totals = computeGroupExposureTotals(positions: positions, pendingOrders: pendingOrders, symbolInfo: info);
    if (!totals.hasOpenSl && !totals.hasPendingSl && !totals.hasOpenTp && !totals.hasPendingTp) return null;

    final tokens = context.tokens;
    return Wrap(
      spacing: 14,
      runSpacing: 2,
      children: [
        _exposureClauseText(
          context: context,
          label: 'SL',
          hasOpen: totals.hasOpenSl,
          hasPending: totals.hasPendingSl,
          openUsd: totals.slOpenUsd,
          withPendingUsd: totals.slWithPendingUsd,
          activeColor: tokens.negative,
        ),
        _exposureClauseText(
          context: context,
          label: 'TP',
          hasOpen: totals.hasOpenTp,
          hasPending: totals.hasPendingTp,
          openUsd: totals.tpOpenUsd,
          withPendingUsd: totals.tpWithPendingUsd,
          activeColor: tokens.positive,
        ),
      ],
    );
  }

  Widget _exposureClauseText({
    required BuildContext context,
    required String label,
    required bool hasOpen,
    required bool hasPending,
    required double openUsd,
    required double withPendingUsd,
    required Color activeColor,
  }) {
    final theme = Theme.of(context);
    final baseStyle = theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700);

    if (!hasOpen && !hasPending) {
      return Text(
        '$label not set',
        style: baseStyle?.copyWith(color: theme.colorScheme.onSurfaceVariant, fontWeight: FontWeight.w600),
      );
    }

    final buffer =
        StringBuffer('$label ${formatMoney(hasOpen ? openUsd : withPendingUsd, currency)}');
    if (hasPending) {
      buffer.write(
        hasOpen ? ' · +${formatMoney(withPendingUsd - openUsd, currency)} pending' : ' pending',
      );
    }
    return Text(buffer.toString(), style: baseStyle?.copyWith(color: activeColor));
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
          ScaleInSheet(symbol: symbol, side: side, initialVolume: smallestVolume, initialStopLoss: currentSl),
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
                    'target or its outer stop loss instead of banking a percentage off its peak.\n\n'
                    'Only this grid is affected -- never other grids, never other accounts. It stays set '
                    'across cycles until you switch it back off, which restores your give-back percentage.\n\n'
                    'Does not touch the trailing stop, which is its own switch.'
              : 'Re-arms the give-back lock on this $symbol grid at the percentage it was deployed with. '
                    'If the grid is already past its arm level and off its peak, this can close the cycle '
                    'within seconds.\n\n'
                    'Does not touch the trailing stop, which is its own switch.',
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

  Future<void> _confirmTrailing(BuildContext context, String orderId, bool enabled) async {
    final symbol = positions.isNotEmpty ? positions.first.symbol : pendingOrders.first.symbol;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(enabled ? 'Arm the trailing stop?' : 'Turn the trailing stop off?'),
        content: Text(
          enabled
              ? 'Arms a Chandelier ATR trailing stop on this $symbol grid, so every open leg gets a stop '
                    'that follows price and only ever tightens. Legs that fill later start trailing too.\n\n'
                    'This will move these legs off the outer stop loss you deployed with. Only this grid '
                    'is affected -- never other grids, never other accounts.'
              : 'Stops the trail tightening this $symbol grid any further.\n\n'
                    'Every open leg keeps exactly the stop loss it has right now -- nothing is widened and '
                    'nothing is closed. If you want a stop moved back out, edit it directly.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(enabled ? 'Arm trail' : 'Turn off'),
          ),
        ],
      ),
    );
    if (confirmed == true) onSetTrailing(orderId, enabled);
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
    final result = await showModalBottomSheet<ModifySlTpResult>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => Consumer(
        builder: (_, ref, __) => ModifySlTpSheet(
          title: '$symbol · $orderId',
          subtitle: 'Applies to every leg in this group at once (${positions.length} tranche(s)).',
          showPipsFields: ref.watch(featureFlagsProvider).showPipsFields,
        ),
      ),
    );
    if (result != null) {
      onModify(
        ModifySlTpPayload(
          orderId: orderId,
          mode: result.mode,
          sl: result.wireSl,
          tp: result.wireTp,
          slMoney: result.slMoney,
          slMoneySide: result.slMoneySide,
          tpMoney: result.tpMoney,
        ),
      );
    }
  }

  Future<void> _showModifyGridSheet(
    BuildContext context,
    String orderId,
    String symbol,
    List<PendingOrder> restingLegs,
  ) async {
    final currentOuterSl = _currentOuterSl();
    final result = await showModalBottomSheet<ModifyGridResult>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => ModifyGridSheet(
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
class PnlBadge extends StatelessWidget {
  const PnlBadge({super.key, required this.value, required this.color, this.identity});

  final double value;
  final Color color;

  /// The group this badge totals, so a reused header never flashes another
  /// group's figure as if it had moved.
  final Object? identity;

  @override
  Widget build(BuildContext context) {
    return LiveFlash(
      value: value,
      identity: identity,
      borderRadius: BorderRadius.circular(8),
      bleed: const EdgeInsets.all(2),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
        child: Text(
          value.toStringAsFixed(2),
          style: TextStyle(
            color: color,
            fontWeight: FontWeight.bold,
            fontSize: 12,
            fontFeatures: AppTypography.numericFeatures,
          ),
        ),
      ),
    );
  }
}

class TranchePositionRow extends StatelessWidget {
  const TranchePositionRow({
    super.key,
    required this.position,
    required this.onClose,
    required this.onModify,
    required this.rescue,
    required this.canHedge,
    required this.hedgeUnavailableReason,
    required this.showRescue,
    required this.enabled,
    required this.onArmRescue,
    required this.onEndRescue,
    this.eaRescueConfig,
    this.lastRescueRejection,
    this.lastRescueEnded,
    this.symbolInfo,
    this.currency,
    this.onNewTranche,
    this.onOpenCloseAtProfit,
    this.onOpenLockSlBe,
  });

  final BasketPosition position;
  final ValueChanged<int> onClose;
  final bool Function(ModifySlTpPayload) onModify;

  /// Non-null only while a rescue is actively running on THIS tranche leg
  /// (InpRescueAdoptOwnTranche opted in). See [BasketPosition.isHedgeable]
  /// for whether arming one is even offered when this is null.
  final RescueEntry? rescue;
  final bool canHedge;
  final String hedgeUnavailableReason;
  final bool showRescue;
  final bool enabled;
  final void Function(int ticket, double netTargetMoney, double? hedgeSlDistance, bool deleverage)
      onArmRescue;
  final void Function(int ticket, RescueMode mode) onEndRescue;
  final EaRescueConfigValues? eaRescueConfig;
  final RescueRejectedPayload? lastRescueRejection;

  /// The most recent rescue on this account that ENDED, rendered only once
  /// its ticket matches AND [rescue] is null -- it already left that field
  /// by absence, so this is the only way this row explains why.
  final RescueEndedPayload? lastRescueEnded;

  /// Tick meta for this leg's symbol, passed straight through to
  /// [PositionCard] for its SL/TP $ figures.
  final SymbolInfo? symbolInfo;
  final String? currency;

  /// Opens the group's Scale In sheet -- [PositionGroupCard] wires this to
  /// its own `_showScaleInSheet`, so "New Tranche" here is that same flow,
  /// just offered per-leg instead of only from the group header.
  final VoidCallback? onNewTranche;
  final VoidCallback? onOpenCloseAtProfit;
  final VoidCallback? onOpenLockSlBe;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final digits = _priceDigits(position);
    final rescueEnded = lastRescueEnded?.hostTicket == position.ticket ? lastRescueEnded : null;

    return Dismissible(
      key: ValueKey('position-${position.ticket}'),
      direction: DismissDirection.horizontal,
      // A click the moment the swipe passes the point where letting go would
      // act -- and again if it is dragged back below it.
      onUpdate: (details) {
        if (details.reached != details.previousReached) AppHaptics.selection();
      },
      background: _SwipeBackground(
        alignment: Alignment.centerLeft,
        color: context.tokens.brand,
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
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            PositionCard(
              position: position,
              pnl: position.floatingPnl,
              symbolInfo: symbolInfo,
              currency: currency,
              metaPrefix: position.tranche,
              infoChips: [
                if (position.volume != null) InfoChip(label: '${position.volume!.toStringAsFixed(2)} lots'),
                if (position.openPrice != null)
                  InfoChip(label: 'Entry ${position.openPrice!.toStringAsFixed(digits)}'),
                if (position.currentPrice != null)
                  InfoChip(label: 'Now ${position.currentPrice!.toStringAsFixed(digits)}'),
                InfoChip(label: 'swap ${position.swap.toStringAsFixed(2)}'),
                InfoChip(label: 'comm ${position.commission.toStringAsFixed(2)}'),
              ],
              onOpenChart: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => TradingViewChartScreen(symbol: position.symbol)),
              ),
              onCloseAtProfit: onOpenCloseAtProfit,
              closeAtProfitDisabledReason: onOpenCloseAtProfit == null ? 'Not available right now' : null,
              onLockSlBe: onOpenLockSlBe,
              lockSlBeDisabledReason: onOpenLockSlBe == null ? 'Not available right now' : null,
              onAdvanced: () => _showEditSheet(context),
              onNewTranche: onNewTranche,
              newTrancheDisabledReason: onNewTranche == null ? 'Not available right now' : null,
              // A tap alternative to swipe-left, through the same confirm.
              onClose: enabled ? () => _confirmClose(context) : null,
            ),
            if (rescue != null) ...[
              const Divider(height: 20),
              RescuePanel(
                rescue: rescue!,
                enabled: enabled,
                onEnd: (mode) => onEndRescue(position.ticket, mode),
                maxHedgesCeiling: eaRescueConfig?.maxHedgesCeiling,
              ),
            ] else if (showRescue && position.isHedgeable) ...[
              const SizedBox(height: 8),
              if (lastRescueRejection?.ticket == position.ticket) ...[
                RejectionBanner(reason: lastRescueRejection!.reason),
                const SizedBox(height: 8),
              ] else if (rescueEnded != null) ...[
                EndedBanner(
                  message: 'Rescue ${rescueEnded.succeeded ? 'completed' : 'ended'}: ${rescueEnded.endReason.label}',
                  succeeded: rescueEnded.succeeded,
                ),
                const SizedBox(height: 8),
              ],
              Align(
                alignment: Alignment.centerLeft,
                child: canHedge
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
                    : Tooltip(
                        message: hedgeUnavailableReason,
                        child: OutlinedButton.icon(
                          onPressed: null,
                          icon: const Icon(Icons.shield_outlined, size: 16),
                          label: const Text('Rescue N/A'),
                        ),
                      ),
              ),
            ],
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
    return guessPriceDigits(reference);
  }

  Future<void> _confirmClose(BuildContext context) async {
    final confirmed = await confirmDestructiveAction(
      context,
      title: 'Close position',
      confirmLabel: 'Close',
      body: 'This immediately force-closes ${position.symbol} ${position.tranche} ticket #${position.ticket} at market.',
    );
    if (confirmed == true) onClose(position.ticket);
  }

  Future<void> _showEditSheet(BuildContext context) async {
    final result = await showModalBottomSheet<ModifySlTpResult>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => Consumer(
        builder: (_, ref, __) => ModifySlTpSheet(
          title: '${position.symbol} · ${position.tranche} · #${position.ticket}',
          initialSl: position.sl,
          initialTp: position.tp,
          showApplyToAll: true,
          applyToAllLabel: 'Apply to all active ${position.symbol} positions',
          showPipsFields: ref.watch(featureFlagsProvider).showPipsFields,
          infoRows: [
            EditSheetRow(label: 'Floating P/L', value: position.floatingPnl.toStringAsFixed(2)),
            EditSheetRow(label: 'Swap', value: position.swap.toStringAsFixed(2)),
            EditSheetRow(label: 'Commission', value: position.commission.toStringAsFixed(2)),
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
          sl: result.wireSl,
          tp: result.wireTp,
          slMoney: result.slMoney,
          slMoneySide: result.slMoneySide,
          tpMoney: result.tpMoney,
        ),
      );
    }
  }
}

/// One resting order inside a group card -- an order waiting at the
/// broker, not a position.
///
/// Deliberately quieter than [TranchePositionRow] and with no swipe
/// actions: it has no floating P&L to badge (it has cost nothing yet), and a
/// swipe-to-cancel would be the one destructive action on this screen with
/// no risk figure attached to it. Instead [onTap] opens [PendingOrderSheet],
/// which prices the order at its SL/TP as it is edited and puts Cancel
/// behind a confirmation. Grid legs open the same sheet with only SL/TP
/// editable -- their level belongs to the grid's Edit grid sheet.
class PendingOrderRow extends StatelessWidget {
  const PendingOrderRow({super.key, required this.order, this.onTap});

  final PendingOrder order;

  /// Null (disconnected, or no handler) leaves the row read-only.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    // Same heuristic TranchePositionRow uses -- a pending order carries no
    // digit count either.
    final digits = guessPriceDigits(order.price);

    final row = Opacity(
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
                  ),
                ),
                if (onTap != null) Icon(Icons.edit_outlined, size: 14, color: muted),
              ],
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                if (order.type != null) InfoChip(label: order.type!.label),
                InfoChip(label: '${order.volume.toStringAsFixed(2)} lots'),
                InfoChip(label: 'Entry ${order.price.toStringAsFixed(digits)}'),
                if (order.sl != null) InfoChip(label: 'SL ${order.sl!.toStringAsFixed(digits)}'),
                if (order.tp != null) InfoChip(label: 'TP ${order.tp!.toStringAsFixed(digits)}'),
              ],
            ),
          ],
        ),
      ),
    );
    if (onTap == null) return row;
    return InkWell(key: ValueKey('pending-row-${order.ticket}'), onTap: onTap, child: row);
  }
}

/// A small, neutral, rounded chip for a single info fact (lot size, entry
/// price, current price, swap, commission) inside a compact trade row.
class InfoChip extends StatelessWidget {
  const InfoChip({super.key, required this.label});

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

class _SwipeBackground extends StatelessWidget {
  const _SwipeBackground({required this.alignment, required this.color, required this.icon, required this.label});

  final Alignment alignment;
  final Color color;
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    // Readable on whichever accent fills this side (white was 1.5-3.8:1).
    final foreground = AppTokens.readableOn(color);
    return Container(
      color: color,
      alignment: alignment,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (alignment == Alignment.centerRight) ...[
            Text(label, style: TextStyle(color: foreground)),
            const SizedBox(width: 8),
          ],
          Icon(icon, color: foreground),
          if (alignment == Alignment.centerLeft) ...[
            const SizedBox(width: 8),
            Text(label, style: TextStyle(color: foreground)),
          ],
        ],
      ),
    );
  }
}
