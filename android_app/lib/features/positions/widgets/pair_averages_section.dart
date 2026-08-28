import 'package:flutter/material.dart';

import '../../../core/models/basket_status.dart';
import '../../../core/models/ea_config.dart';
import '../../../core/models/execute_order.dart';
import '../../../core/models/symbol_info.dart';
import '../../../core/models/tp_ladder.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/position_average_calculator.dart';
import '../../../core/utils/price_format.dart';
import '../../../core/utils/symbol_breakeven_calculator.dart';
import '../../dashboard/widgets/feature_info_icon.dart';

/// Per-pair average entry, one block per (symbol, side).
///
/// Answers "what did I actually pay for my XAUUSD?" when a position was built
/// up over several fills at different prices -- the figure MT5 shows per
/// ticket but never for the pair as a whole.
///
/// BUY and SELL are shown side by side rather than merged. On a hedging
/// account both can be open on one symbol at once, and a blended average
/// across them would describe no exposure anyone holds. Grouping is by pair
/// rather than by deploy for the same reason: two grids and a manual trade on
/// XAUUSD are one position in the trader's head, and three averages would
/// answer a question nobody asked.
class PairAveragesSection extends StatelessWidget {
  const PairAveragesSection({
    super.key,
    required this.positions,
    required this.title,
    this.onModifySide,
    this.enabled = true,
    this.onSetSymbolBreakevenClose,
    this.symbolBreakevenCloseStatus,
    this.symbolBreakevenIntent = const {},
    this.symbolBreakevenDefaults,
    this.symbolInfoForSymbol,
    this.spreadForSymbol,
    this.onQuickAddAlert,
    this.symbolCommandable,
    this.onModifyTpLadder,
    this.tpLadderStatusFor,
  });

  final List<BasketPosition> positions;

  /// Names whose positions these are. Managed and hand-opened are rendered as
  /// separate sections rather than pooled, matching the split the rest of the
  /// app keeps (totalFloatingPnl deliberately excludes hand-opened trades).
  final String title;

  /// Opens the SL/TP editor scoped to this symbol AND side. Null hides the
  /// control entirely. When non-null, whether it's actually enabled for a
  /// given symbol also depends on [symbolCommandable] -- the EA still
  /// refuses MODIFY_SL_TP on a leg outside its Basket Command Scope, even
  /// for a symbol this callback is wired for.
  final void Function(String symbol, OrderSide side)? onModifySide;

  final bool enabled;

  /// Arms/disarms Symbol Breakeven Auto-Close for one symbol. Null hides the
  /// control entirely -- same [symbolCommandable] caveat as [onModifySide].
  final void Function(String symbol, bool enabled)? onSetSymbolBreakevenClose;

  /// Live armed/net/buffer for one symbol, read straight from the EA's own
  /// BASKET_STATUS broadcast rather than mirrored client state -- see
  /// [SymbolBreakevenCloseStatus]'s own doc comment for why. Returns null
  /// when the symbol isn't currently armed.
  final SymbolBreakevenCloseStatus? Function(String symbol)?
  symbolBreakevenCloseStatus;

  /// Symbols this app ASKED to arm, from [AccountSnapshot.symbolBreakevenIntent].
  /// Compared against [symbolBreakevenCloseStatus] so a request the EA is not
  /// running -- lost to a restart, or refused by a full arm table -- can be
  /// named instead of just quietly reading "Not armed".
  final Set<String> symbolBreakevenIntent;

  /// The EA's own buffer terms, for the pre-arm threshold preview. Null on an
  /// EA build that does not report them, in which case no figure is shown --
  /// never one assumed from the compiled defaults.
  final EaSymbolBreakevenDefaults? symbolBreakevenDefaults;

  /// Tick meta for the preview's money-per-price ratio. Null when the symbol's
  /// SYMBOL_INFO has not streamed yet; the preview then shows no figure.
  final SymbolInfo? Function(String symbol)? symbolInfoForSymbol;

  /// Live `ask - bid` as a PRICE distance, matching what the EA's
  /// ComputeSymbolCloseBuffer reads. Null when no tick is cached.
  final double? Function(String symbol)? spreadForSymbol;

  /// Opens the alert-creation sheet (Phase 4), pre-filled for this side's
  /// P&L. Null hides the affordance -- callers gate this on the `showAlerts`
  /// visibility flag, same as every other optional control here.
  final void Function(PositionSideAverage side)? onQuickAddAlert;

  /// Whether a basket command sent for this symbol will actually reach at
  /// least one position here right now, per `BasketStatus.canCommand`. Null
  /// means "always" -- the managed section never passes this, since an
  /// EA-managed leg is by definition always in scope.
  ///
  /// When this returns false for a symbol that [onModifySide] or
  /// [onSetSymbolBreakevenClose] is non-null for, the control still renders,
  /// disabled, with the reason stated -- same convention as
  /// UnmanagedPositionCard's "Rescue N/A": a button that would silently do
  /// nothing is worse than no button, but hiding it entirely leaves the
  /// trader wondering why it's missing.
  final bool Function(String symbol)? symbolCommandable;

  /// Opens the Take-Profit Ladder editor scoped to this symbol AND side.
  /// Null hides the control entirely -- same [symbolCommandable] caveat as
  /// [onModifySide].
  final void Function(String symbol, OrderSide direction)? onModifyTpLadder;

  /// Live armed Take-Profit Ladder for one (symbol, direction) side, read
  /// straight from the EA's own BASKET_STATUS broadcast -- same
  /// "bind to what the EA actually has armed" rule
  /// [symbolBreakevenCloseStatus] already follows. Null/absent means no
  /// ladder is currently armed on that side.
  final TpLadderStatus? Function(String symbol, OrderSide direction)?
  tpLadderStatusFor;

  @override
  Widget build(BuildContext context) {
    final averages = averagesBySymbolAndSide(
      positions,
      tickInfoForSymbol: symbolInfoForSymbol == null
          ? null
          : (symbol) {
              final info = symbolInfoForSymbol!(symbol);
              if (info == null) return null;
              return (tickValue: info.tickValue, tickSize: info.tickSize);
            },
    );
    if (averages.isEmpty) return const SizedBox.shrink();

    final bySymbol = <String, List<PositionSideAverage>>{};
    for (final side in averages) {
      bySymbol.putIfAbsent(side.symbol, () => []).add(side);
    }
    final symbols = bySymbol.keys.toList();

    final theme = Theme.of(context);
    final tokens = context.tokens;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: tokens.fillOf(tokens.brand),
                    borderRadius: BorderRadius.circular(AppRadius.sm - 4),
                  ),
                  child: Icon(Icons.functions, size: 14, color: tokens.brand),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    title,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const FeatureInfoIcon(
                  title: 'Average entry per pair',
                  explanation:
                      'When a position is built up over several fills, each ticket keeps its own entry '
                      'price. This is what the pair cost you as a whole: every fill weighted by its lot '
                      'size, so a bigger fill pulls the average further toward its price.\n\n'
                      'Buys and sells are listed separately. They make money in opposite directions, so '
                      'one blended number across both would describe no position you actually hold.\n\n'
                      'The distance shown is how far price still has to move in that side\'s favour to '
                      'reach the average. Reaching it clears the PRICE difference only — swap and '
                      'commission are charged on top, so the cost line beside it is what still has to be '
                      'earned before you are genuinely flat.',
                  example:
                      'Bought 1.00 lot at 20 and 2.00 lots at 10:\n'
                      '  (20 x 1 + 10 x 2) / 3 = 13.333\n'
                      'Not 15 — the 10 carries twice the size.',
                ),
              ],
            ),
            AppSpacing.gapSm,
            for (final symbol in symbols) ...[
              _SymbolBlock(
                symbol: symbol,
                sides: bySymbol[symbol]!,
                positions: positions,
                enabled: enabled,
                commandable: symbolCommandable?.call(symbol) ?? true,
                onModifySide: onModifySide,
                onSetSymbolBreakevenClose: onSetSymbolBreakevenClose,
                symbolBreakevenCloseStatus: symbolBreakevenCloseStatus?.call(
                  symbol,
                ),
                symbolBreakevenIntent: symbolBreakevenIntent,
                symbolBreakevenDefaults: symbolBreakevenDefaults,
                spread: spreadForSymbol?.call(symbol),
                tickValue: symbolInfoForSymbol?.call(symbol)?.tickValue,
                tickSize: symbolInfoForSymbol?.call(symbol)?.tickSize,
                tickInfoSourceProvided: symbolInfoForSymbol != null,
                onQuickAddAlert: onQuickAddAlert,
                onModifyTpLadder: onModifyTpLadder,
                tpLadderStatusFor: tpLadderStatusFor,
              ),
              if (symbol != symbols.last) AppSpacing.gapMd,
            ],
            AppSpacing.gapXs,
          ],
        ),
      ),
    );
  }
}

/// Everything under one symbol heading: each side's [_SideRow], then the
/// breakeven-close control pooled over both. Split out from
/// [PairAveragesSection.build] because the modify/breakeven controls both
/// need [commandable], computed once per symbol rather than recomputed per
/// widget.
class _SymbolBlock extends StatelessWidget {
  const _SymbolBlock({
    required this.symbol,
    required this.sides,
    required this.positions,
    required this.enabled,
    required this.commandable,
    this.onModifySide,
    this.onSetSymbolBreakevenClose,
    this.symbolBreakevenCloseStatus,
    required this.symbolBreakevenIntent,
    this.symbolBreakevenDefaults,
    this.spread,
    this.tickValue,
    this.tickSize,
    required this.tickInfoSourceProvided,
    this.onQuickAddAlert,
    this.onModifyTpLadder,
    this.tpLadderStatusFor,
  });

  final String symbol;
  final List<PositionSideAverage> sides;

  /// All positions passed to [PairAveragesSection], used only to rebuild
  /// [SymbolLegSnapshot]s for the breakeven preview -- [sides] already
  /// aggregates everything else this block needs.
  final List<BasketPosition> positions;
  final bool enabled;

  /// Whether a basket command for [symbol] reaches at least one position
  /// here right now. See [PairAveragesSection.symbolCommandable].
  final bool commandable;
  final void Function(String symbol, OrderSide side)? onModifySide;
  final void Function(String symbol, bool enabled)? onSetSymbolBreakevenClose;
  final SymbolBreakevenCloseStatus? symbolBreakevenCloseStatus;
  final Set<String> symbolBreakevenIntent;
  final EaSymbolBreakevenDefaults? symbolBreakevenDefaults;
  final double? spread;
  final double? tickValue;
  final double? tickSize;

  /// Whether [PairAveragesSection.symbolInfoForSymbol] was given at all --
  /// distinct from whether it actually resolved [tickValue]/[tickSize] for
  /// this symbol. A caller that omits the callback entirely is opting out of
  /// the $ risk/profit figures on purpose (see [averagesBySymbolAndSide]'s
  /// doc comment); a caller that supplies it but hasn't cached this symbol's
  /// SYMBOL_INFO yet is a transient "still waiting" state -- [_SideRow] shows
  /// nothing for the first and a fallback line for the second.
  final bool tickInfoSourceProvided;
  final void Function(PositionSideAverage side)? onQuickAddAlert;
  final void Function(String symbol, OrderSide direction)? onModifyTpLadder;
  final TpLadderStatus? Function(String symbol, OrderSide direction)?
  tpLadderStatusFor;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: tokens.border, width: AppStroke.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final side in sides) ...[
            _SideRow(
              side: side,
              enabled: enabled && commandable,
              onModify: onModifySide == null
                  ? null
                  : () => onModifySide!(side.symbol, side.direction),
              onModifyTpLadder: onModifyTpLadder == null
                  ? null
                  : () => onModifyTpLadder!(side.symbol, side.direction),
              tpLadderStatus: tpLadderStatusFor?.call(
                side.symbol,
                side.direction,
              ),
              modifyDisabledReason: commandable
                  ? null
                  : 'Out of Basket Command Scope — turn this on in Settings > EA Tuning > '
                        'Basket Command Scope to modify hand-opened trades.',
              tickInfoSourceProvided: tickInfoSourceProvided,
              onQuickAddAlert: onQuickAddAlert == null
                  ? null
                  : () => onQuickAddAlert!(side),
            ),
            AppSpacing.gapSm,
          ],
          if (onSetSymbolBreakevenClose != null)
            _SymbolBreakevenCloseControl(
              symbol: symbol,
              enabled: enabled && commandable,
              outOfScope: !commandable,
              status: symbolBreakevenCloseStatus,
              intendedArmed: symbolBreakevenIntent.contains(symbol),
              // Both sides pooled, matching the EA: its rule closes every
              // position on the symbol and sizes the buffer over all of them,
              // regardless of direction.
              netPnl: sides.fold<double>(0, (sum, side) => sum + side.netPnl),
              previewBuffer: symbolCloseBufferPreview(
                spread: spread,
                tickValue: tickValue,
                tickSize: tickSize,
                legs: [
                  for (final position in positions)
                    if (position.symbol == symbol &&
                        position.openPrice != null &&
                        position.volume != null)
                      SymbolLegSnapshot(
                        openPrice: position.openPrice!,
                        volume: position.volume!,
                      ),
                ],
                flatFloor: symbolBreakevenDefaults?.flatFloor,
                spreadMult: symbolBreakevenDefaults?.spreadMult,
                pctOfPrice: symbolBreakevenDefaults?.pctOfPrice,
              ),
              onSetArmed: (armed) => onSetSymbolBreakevenClose!(symbol, armed),
            ),
        ],
      ),
    );
  }
}

class _SideRow extends StatelessWidget {
  const _SideRow({
    required this.side,
    required this.enabled,
    this.onModify,
    this.onModifyTpLadder,
    this.tpLadderStatus,
    this.modifyDisabledReason,
    required this.tickInfoSourceProvided,
    this.onQuickAddAlert,
  });

  final PositionSideAverage side;
  final bool enabled;
  final VoidCallback? onModify;

  /// Opens the Take-Profit Ladder editor for this side. Null hides the
  /// control entirely, same convention as [onModify].
  final VoidCallback? onModifyTpLadder;

  /// This side's currently-armed ladder, straight from BASKET_STATUS. Null
  /// means nothing is armed.
  final TpLadderStatus? tpLadderStatus;

  /// Why the Modify button is disabled right now, shown as its tooltip
  /// instead of the usual "Set SL/TP for..." -- null means either it's
  /// enabled, or [onModify] is null and no button renders at all.
  final String? modifyDisabledReason;

  /// See [_SymbolBlock.tickInfoSourceProvided].
  final bool tickInfoSourceProvided;
  final VoidCallback? onQuickAddAlert;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final isBuy = side.direction == OrderSide.buy;
    final sideColor = isBuy ? tokens.positive : tokens.negative;
    final distance = side.distanceToBreakeven;
    final showRiskRow = side.riskToSlUsd != null || side.profitToTpUsd != null;
    final pnlColor = side.isNetPositive
        ? tokens.positive
        : theme.colorScheme.error;

    return Container(
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: tokens.fillOf(sideColor),
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: Border(left: BorderSide(color: sideColor, width: 3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: tokens.fillOf(sideColor),
                  borderRadius: AppRadius.pillShape,
                  border: Border.all(
                    color: tokens.strokeOf(sideColor),
                    width: AppStroke.hairline,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      isBuy ? Icons.arrow_upward : Icons.arrow_downward,
                      size: 10,
                      color: sideColor,
                    ),
                    const SizedBox(width: 3),
                    Text(
                      isBuy ? 'BUY' : 'SELL',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: sideColor,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  '${side.symbol}  ·  ${side.totalVolume.toStringAsFixed(2)} lots'
                  '${side.legCount > 1 ? ' over ${side.legCount} fills' : ''}',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (onQuickAddAlert != null)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  color: tokens.textSecondary,
                  tooltip: 'Add a P&L alert for this side',
                  icon: const Icon(Icons.add_alert_outlined),
                  onPressed: onQuickAddAlert,
                ),
              if (onModify != null)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  color: tokens.textSecondary,
                  tooltip:
                      modifyDisabledReason ??
                      'Set SL/TP for these ${isBuy ? 'buys' : 'sells'}',
                  icon: const Icon(Icons.tune),
                  onPressed: enabled ? onModify : null,
                ),
              if (onModifyTpLadder != null)
                IconButton(
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  color: tokens.textSecondary,
                  tooltip:
                      modifyDisabledReason ??
                      'Set a Take-Profit Ladder for these ${isBuy ? 'buys' : 'sells'}',
                  icon: const Icon(Icons.stacked_line_chart),
                  onPressed: enabled ? onModifyTpLadder : null,
                ),
            ],
          ),
          AppSpacing.gapSm,
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                flex: 3,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'AVERAGE ENTRY',
                      style: theme.textTheme.labelSmall?.copyWith(
                        letterSpacing: 0.6,
                        color: tokens.textSecondary,
                      ),
                    ),
                    Text(
                      formatQuoteDistance(side.weightedAverageEntry),
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontFeatures: AppTypography.numericFeatures,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Flexible(
                flex: 2,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.fillOf(pnlColor),
                    borderRadius: AppRadius.pillShape,
                    border: Border.all(
                      color: tokens.strokeOf(pnlColor),
                      width: AppStroke.hairline,
                    ),
                  ),
                  // The cost line. Reaching the average entry clears the PRICE
                  // difference only -- MT5's POSITION_PROFIT excludes swap and
                  // commission, so a side sitting exactly on its average is
                  // still down by these. Shown beside the figure rather than
                  // folded into it, the same way bankedCost sits beside a
                  // rescue's banked profit.
                  child: Text(
                    side.costs != 0
                        ? 'P/L ${side.grossPnl.toStringAsFixed(2)} on price, '
                              '${side.costs.toStringAsFixed(2)} in swap and commission '
                              '→ ${side.netPnl.toStringAsFixed(2)} net'
                        : 'P/L ${side.netPnl.toStringAsFixed(2)}',
                    textAlign: TextAlign.right,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: pnlColor,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ],
          ),
          AppSpacing.gapSm,
          Container(
            decoration: BoxDecoration(
              color: tokens.surface,
              borderRadius: BorderRadius.circular(AppRadius.sm),
              border: Border.all(
                color: tokens.border,
                width: AppStroke.hairline,
              ),
            ),
            child: Column(
              children: [
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: _StatCell(
                          icon: Icons.shield_outlined,
                          text: _stopSummaryLabel('SL', side.sl),
                        ),
                      ),
                      VerticalDivider(
                        width: 1,
                        thickness: AppStroke.hairline,
                        color: tokens.border,
                      ),
                      Expanded(
                        child: _StatCell(
                          icon: Icons.flag_outlined,
                          text: _stopSummaryLabel('TP', side.tp),
                        ),
                      ),
                    ],
                  ),
                ),
                if (showRiskRow) ...[
                  Divider(
                    height: 1,
                    thickness: AppStroke.hairline,
                    color: tokens.border,
                  ),
                  IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          child: side.riskToSlUsd == null
                              ? const SizedBox.shrink()
                              : _StatCell(
                                  icon: Icons.arrow_downward,
                                  text:
                                      'Risk \$${side.riskToSlUsd!.toStringAsFixed(2)} to SL',
                                  valueColor: tokens.negative,
                                ),
                        ),
                        VerticalDivider(
                          width: 1,
                          thickness: AppStroke.hairline,
                          color: tokens.border,
                        ),
                        Expanded(
                          child: side.profitToTpUsd == null
                              ? const SizedBox.shrink()
                              : _StatCell(
                                  icon: Icons.arrow_upward,
                                  text:
                                      'Profit \$${side.profitToTpUsd!.toStringAsFixed(2)} to TP',
                                  valueColor: tokens.positive,
                                ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (!showRiskRow &&
              tickInfoSourceProvided &&
              (!side.sl.noneSet || !side.tp.noneSet)) ...[
            // A stop IS set and the caller wants $ figures (it supplied
            // symbolInfoForSymbol), but this symbol's SYMBOL_INFO hasn't been
            // cached yet -- typically a few seconds right after a hand-opened
            // position first appears, before SUBSCRIBE_SYMBOLS's resend
            // round-trip completes. Say so rather than omitting the line
            // outright, which read as "this feature doesn't exist" instead of
            // "not yet". A caller that never supplied symbolInfoForSymbol is
            // opting out on purpose (see averagesBySymbolAndSide's doc
            // comment) and gets exactly the old silent-omission behaviour.
            AppSpacing.gapXs,
            Text(
              'Risk/profit unavailable — waiting for price data',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontStyle: FontStyle.italic,
              ),
            ),
          ],
          if (distance != null) ...[
            AppSpacing.gapSm,
            Text(
              distance > 0
                  ? '${formatQuoteDistance(distance)} still to go — price must '
                        '${isBuy ? 'rise' : 'fall'} that far to reach it'
                  : 'Past it by ${formatQuoteDistance(distance.abs())}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: distance > 0
                    ? theme.colorScheme.onSurfaceVariant
                    : tokens.positive,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 3),
            // Decorative fill weight only, not a derived "% there" statistic --
            // fills happen at arbitrary prices with no fixed starting point, so
            // there is no honest total range to compute a real percentage
            // against. Nearer the average (small relative to its own price)
            // fills more of the bar; past it always reads full.
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: Stack(
                children: [
                  Container(height: 4, color: tokens.border),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FractionallySizedBox(
                      widthFactor: _distanceBarFraction(
                        distance,
                        side.weightedAverageEntry,
                      ),
                      child: Container(
                        height: 4,
                        color: distance > 0 ? sideColor : tokens.positive,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (tpLadderStatus != null && tpLadderStatus!.levels.isNotEmpty) ...[
            AppSpacing.gapSm,
            Text(
              [
                for (var i = 0; i < tpLadderStatus!.levels.length; i++)
                  'TP${i + 1} ${formatQuoteDistance(tpLadderStatus!.levels[i].price)} '
                      '(${tpLadderStatus!.levels[i].percent.toStringAsFixed(0)}%'
                      '${tpLadderStatus!.levels[i].fired ? ' · hit' : ''})',
              ].join('   ·   '),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          if (side.excludedLegs > 0) ...[
            AppSpacing.gapXs,
            // Never present a partial average as the whole one.
            Text(
              'Average covers ${side.legCount - side.excludedLegs} of ${side.legCount} fills — '
              'this EA build does not report an entry price for the ${side.excludedLegs == 1 ? 'other' : 'others'}.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.outline,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Decorative-only fill weight for [_SideRow]'s distance-to-average bar. See
/// the call site's comment for why this is not a real "percent there" figure.
double _distanceBarFraction(double distance, double referencePrice) {
  if (distance <= 0) return 1;
  if (referencePrice == 0) return 0.5;
  final relative = distance.abs() / referencePrice;
  return (1 / (1 + relative * 200)).clamp(0.06, 0.92);
}

/// One cell of the SL/TP/Risk/Profit stat grid in [_SideRow]: a small muted
/// icon beside the same value text the old prose line used, just given a
/// fixed-height table cell instead of being run into a sentence.
class _StatCell extends StatelessWidget {
  const _StatCell({required this.icon, required this.text, this.valueColor});

  final IconData icon;
  final String text;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xs,
      ),
      child: Row(
        children: [
          Icon(
            icon,
            size: 13,
            color: valueColor ?? theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.bodySmall?.copyWith(
                color: valueColor ?? theme.colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Renders one stop field's [SideStopSummary] for [_SideRow]. Unlike a grid
/// leg, hand-opened fills are never forced onto one shared stop, so this can
/// legitimately disagree across legs -- and says so rather than picking one.
String _stopSummaryLabel(String label, SideStopSummary summary) {
  if (summary.noneSet) return '$label not set';
  if (summary.uniformValue != null) {
    final price = formatQuoteDistance(summary.uniformValue!);
    return summary.allSet
        ? '$label $price'
        : '$label $price (${summary.legsSet}/${summary.legCount} fills)';
  }
  return '$label varies across ${summary.legsSet}/${summary.legCount} fills';
}

/// Arm/disarm switch for Symbol Breakeven Auto-Close, sitting under both
/// sides of one symbol -- where the average and distance to it already are.
///
/// Named "Close at breakeven", verb first, because the old label
/// "Breakeven auto-close" read to traders as the far more common meaning of
/// "breakeven" in trading -- MOVE THE STOP TO ENTRY. This rule does not touch
/// a stop loss: `SymbolBreakevenCloseManager::Update` calls
/// `CloseAllPositionsForSymbol` and nothing else. The two features that DO
/// move stops are Global Basket Breakeven and the Grid Breakeven Lock, and the
/// help text points at both.
///
/// v1 arms with the EA's own configured defaults only; no per-arm override
/// fields are exposed here (see docs/USABILITY_ROADMAP.md's Phase 3
/// deviations note). [status] is read live from BASKET_STATUS, never from
/// local state -- see [PairAveragesSection.symbolBreakevenCloseStatus].
class _SymbolBreakevenCloseControl extends StatelessWidget {
  const _SymbolBreakevenCloseControl({
    required this.symbol,
    required this.enabled,
    this.outOfScope = false,
    required this.status,
    required this.intendedArmed,
    required this.netPnl,
    required this.previewBuffer,
    required this.onSetArmed,
  });

  final String symbol;
  final bool enabled;

  /// True when the EA's Basket Command Scope does not currently cover this
  /// symbol's positions -- SET_SYMBOL_BREAKEVEN_CLOSE would arm but
  /// CloseAllPositionsForSymbol would then skip every one of them, per
  /// IsCommandableMagic in BasketManager.mqh. The switch stays visible but
  /// disabled, with this stated instead of the usual preview line, rather
  /// than silently letting a trader arm a rule that will never fire.
  final bool outOfScope;
  final SymbolBreakevenCloseStatus? status;

  /// Whether this app ASKED for the symbol to be armed. Compared against
  /// [status] to detect an arm the EA is not running.
  final bool intendedArmed;

  /// Combined net P&L (price + swap + commission) across both sides of the
  /// symbol -- the same quantity the EA's `net` is, so the preview compares
  /// like with like.
  final double netPnl;

  /// What the trigger would be if armed right now, or null when the figure
  /// cannot be computed honestly. See [symbolCloseBufferPreview].
  final double? previewBuffer;

  final void Function(bool armed) onSetArmed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final armed = status != null;
    // The arm was asked for, the EA is not running it, and the symbol still
    // has positions -- so this is not the one-shot rule having fired.
    final armLost = symbolBreakevenArmLost(
      intendedArmed: intendedArmed,
      eaReportsArmed: armed,
      hasOpenPositions: true,
    );

    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
              vertical: AppSpacing.xs,
            ),
            decoration: BoxDecoration(
              color: tokens.surfaceRaised,
              borderRadius: BorderRadius.circular(AppRadius.sm),
              border: Border.all(
                color: tokens.border,
                width: AppStroke.hairline,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.shield_outlined,
                  size: 16,
                  color: armed ? tokens.positive : tokens.textSecondary,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            'Close at breakeven',
                            style: theme.textTheme.labelMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(width: 4),
                          FeatureInfoIcon(
                            title: 'Close $symbol at breakeven',
                            explanation:
                                'This CLOSES every $symbol position — it does not move your stop '
                                'loss. Nothing about your stops changes when you arm it.\n\n'
                                'It fires the moment the symbol\'s combined profit (price, swap and '
                                'commission together) clears a buffer above zero — not the instant it '
                                'crosses zero. That buffer is not a couple of dollars: it is the '
                                'LARGEST of a flat floor, the real cost of crossing the spread on '
                                'every leg, and a percentage of what the position is worth. On a '
                                'large position the last of those wins, and the trigger is far above '
                                'zero. The line under this switch shows the figure for this symbol '
                                'when the EA reports its settings.\n\n'
                                'The buffer exists because a basket reading exactly \$0.00 can still '
                                'settle below zero: price moves between checks, closing orders fill '
                                'one at a time, and closing-side commission is not always fully '
                                'accrued yet. It makes a loss on the close unlikely and bounded — it '
                                'does not guarantee one is impossible. A large enough gap in price '
                                'can still slip past it.\n\n'
                                'To MOVE stops to breakeven instead, use Global Basket Breakeven '
                                '(Positions → Basket Control) for the whole basket, or Settings → '
                                'EA Tuning → Grid Breakeven Lock for Strategy X grid legs.\n\n'
                                'Arming lives in the EA\'s memory only. If the EA restarts, is '
                                'recompiled or is reattached to the chart, this switches itself off '
                                'and you will need to arm it again.\n\n'
                                'v1 arms with this EA\'s own configured buffer settings; there is no '
                                'per-arm override here yet.',
                          ),
                        ],
                      ),
                      if (outOfScope && !armed)
                        Text(
                          'Out of Basket Command Scope — turn this on in Settings > EA Tuning > '
                          'Basket Command Scope, or these stay hand-managed.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.error,
                          ),
                        )
                      else if (armed)
                        Text(
                          status!.distanceToTrigger > 0
                              ? 'Closes at ${status!.buffer.toStringAsFixed(2)} · '
                                    'net ${status!.net.toStringAsFixed(2)} · '
                                    '${status!.distanceToTrigger.toStringAsFixed(2)} to go'
                              : 'Net ${status!.net.toStringAsFixed(2)} · buffer cleared, closing shortly',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        )
                      else if (previewBuffer != null)
                        // Said BEFORE arming, which is the whole point: the live
                        // buffer only ever appeared once the rule was already
                        // running, so the size of the threshold was a surprise.
                        Text(
                          'Not armed — would close at ≈ ${previewBuffer!.toStringAsFixed(2)} · '
                          'net ${netPnl.toStringAsFixed(2)}',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        )
                      else
                        // No figure rather than a guessed one: either this EA
                        // build doesn't report its buffer settings or the
                        // symbol's tick meta hasn't streamed yet.
                        Text(
                          'Not armed — the trigger scales with position size, not a few dollars. '
                          'Arm to see the exact figure.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.outline,
                          ),
                        ),
                    ],
                  ),
                ),
                Switch(
                  value: armed,
                  onChanged: enabled ? (value) => onSetArmed(value) : null,
                ),
              ],
            ),
          ),
          if (armLost) ...[
            AppSpacing.gapXs,
            _ArmLostNotice(
              symbol: symbol,
              enabled: enabled,
              onRearm: () => onSetArmed(true),
            ),
          ],
        ],
      ),
    );
  }
}

/// "You armed this, the EA is not running it."
///
/// Deliberately NOT an auto-re-arm. This rule CLOSES positions; silently
/// resuming an action-taking rule after an EA restart, while the trader is not
/// watching and the market has moved on, is exactly the destructive assumption
/// CLAUDE.md warns against. State it, offer one tap, let them decide.
class _ArmLostNotice extends StatelessWidget {
  const _ArmLostNotice({
    required this.symbol,
    required this.enabled,
    required this.onRearm,
  });

  final String symbol;
  final bool enabled;
  final VoidCallback onRearm;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // `brand` is the amber attention token -- there is no dedicated `warning`
    // token, and command_bar_screen.dart uses brand for the same purpose.
    final accent = context.tokens.brand;

    return Container(
      padding: const EdgeInsets.fromLTRB(8, 6, 6, 6),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(Icons.warning_amber_rounded, size: 16, color: accent),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              'You armed this for $symbol, but the EA is not running it — most likely it '
              'restarted. Nothing is watching this symbol right now.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: accent,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          TextButton(
            onPressed: enabled ? onRearm : null,
            child: const Text('Re-arm'),
          ),
        ],
      ),
    );
  }
}
