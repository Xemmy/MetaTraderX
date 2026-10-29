import 'package:flutter/material.dart';

import '../../../core/utils/format_money.dart';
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
import 'position_group_card.dart' show ColorAccentExpansionPanel;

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
    this.pendingOrders = const [],
    this.currency,
    this.onModifySide,
    this.enabled = true,
    this.onSetSymbolBreakevenClose,
    this.symbolBreakevenCloseStatus,
    this.symbolBreakevenIntent = const {},
    this.symbolBreakevenDefaults,
    this.onSetSymbolBreakevenLock,
    this.symbolBreakevenLockStatus,
    this.symbolBreakevenLockIntent = const {},
    this.symbolInfoForSymbol,
    this.spreadForSymbol,
    this.onQuickAddAlert,
    this.symbolCommandable,
    this.onModifyTpLadder,
    this.tpLadderStatusFor,
    this.onCloseByRank,
    this.onClosePair,
    this.onCloseAll,
    this.initiallyExpanded = false,
  });

  final List<BasketPosition> positions;

  /// Resting orders belonging to these positions' provenance (unfilled grid
  /// legs). Used only to show what the whole grid risks once they fill.
  final List<PendingOrder> pendingOrders;

  /// Whether each symbol starts showing its full detail (average, stops,
  /// risk, distance, breakeven controls) instead of its one-line summary.
  /// The Positions tab keeps this false so the section stays a few slim
  /// lines; tap a line to open it.
  final bool initiallyExpanded;

  /// Names whose positions these are. Managed and hand-opened are rendered as
  /// separate sections rather than pooled, matching the split the rest of the
  /// app keeps (totalFloatingPnl deliberately excludes hand-opened trades).
  final String title;

  /// Account currency, threaded down to the per-side risk figures. Null
  /// renders bare numbers rather than assuming dollars.
  final String? currency;

  /// Opens the SL/TP editor scoped to this symbol AND side. Null hides the
  /// control entirely. When non-null, whether it's actually enabled for a
  /// given symbol also depends on [symbolCommandable] -- the EA still
  /// refuses MODIFY_SL_TP on a leg outside its Basket Command Scope, even
  /// for a symbol this callback is wired for.
  final void Function(String symbol, OrderSide side)? onModifySide;

  final bool enabled;

  /// Arms/disarms Symbol Breakeven Auto-Close for one symbol, with an
  /// optional user $ profit target (see
  /// [SetSymbolBreakevenClosePayload.targetProfitMoney]) and optional
  /// per-arm overrides of the EA's own buffer terms (see
  /// [SetSymbolBreakevenClosePayload.flatFloor]/`spreadMult`/`pctOfPrice`).
  /// Null hides the control entirely -- same [symbolCommandable] caveat as
  /// [onModifySide].
  final void Function(
    String symbol,
    bool enabled, {
    double? targetProfitMoney,
    double? flatFloor,
    double? spreadMult,
    double? pctOfPrice,
  })?
  onSetSymbolBreakevenClose;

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

  /// Arms/disarms Symbol Breakeven SL-Lock for one symbol -- a DIFFERENT
  /// mechanism from [onSetSymbolBreakevenClose]: this one only moves a stop
  /// loss, scoped to this symbol, at the trader's own $ threshold (there is
  /// no buffer to fall back on, so [thresholdMoney] is required to arm).
  /// Null hides the control entirely -- same [symbolCommandable] caveat as
  /// [onModifySide].
  final void Function(String symbol, bool enabled, {double? thresholdMoney})?
  onSetSymbolBreakevenLock;

  /// Live armed/net/locked for one symbol's SL-Lock, read straight from the
  /// EA's own BASKET_STATUS broadcast. Returns null when the symbol isn't
  /// currently armed.
  final SymbolBreakevenLockStatus? Function(String symbol)?
  symbolBreakevenLockStatus;

  /// Symbols this app ASKED to arm SL-Lock on, from
  /// [AccountSnapshot.symbolBreakevenLockIntent] -- kept separate from
  /// [symbolBreakevenIntent] since the two rules arm/disarm independently.
  final Set<String> symbolBreakevenLockIntent;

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

  /// Opens the "Close top / bottom" sheet for one symbol: rank its legs by
  /// entry price and fully close N from one end. Null hides the control --
  /// same [symbolCommandable] caveat as [onModifySide].
  final void Function(String symbol)? onCloseByRank;

  /// Opens a "close every leg of this pair" sheet. Only the combined panel
  /// passes it -- the per-provenance panels keep Close top / bottom. Null
  /// hides the control; same [symbolCommandable] caveat as [onModifySide].
  final void Function(String symbol)? onClosePair;

  /// Opens a "close every leg in this panel" sheet from the header. Null
  /// hides the control.
  final VoidCallback? onCloseAll;

  @override
  Widget build(BuildContext context) {
    final averages = averagesBySymbolAndSide(
      positions,
      pendingOrders: pendingOrders,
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
      margin: const EdgeInsets.symmetric(vertical: 2),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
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
                if (onCloseAll != null)
                  TextButton.icon(
                    icon: const Icon(Icons.close, size: 16),
                    label: const Text('Close all…'),
                    style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                    onPressed: enabled ? onCloseAll : null,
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
                      'earned before you are genuinely flat.\n\n'
                      'This section\'s title above says which trades it covers. The EA-managed panel '
                      'counts only positions the grid opened, and the hand-opened panel counts only '
                      'trades you placed yourself — so a lot size that looks smaller than you expect is '
                      'usually counting a narrower slice than you had in mind, not missing a trade.\n\n'
                      'The combined panel only blends a side (e.g. XAUUSD BUY) when the EA and your own '
                      'hand-opened trades both have a leg open on that exact side. A hedge or grid leg '
                      'with no matching hand-opened side — or a hand-opened trade with no matching EA '
                      'leg — is left out of this panel entirely; it still appears in its own EA-managed '
                      'or hand-opened panel above. Its Close buttons close exactly the legs it counts '
                      '(EA and hand-opened together) and refuse if any of them is outside the Basket '
                      'Command Scope.',
                  example:
                      'Bought 1.00 lot at 20 and 2.00 lots at 10:\n'
                      '  (20 x 1 + 10 x 2) / 3 = 13.333\n'
                      'Not 15 — the 10 carries twice the size.',
                ),
              ],
            ),
            AppSpacing.gapXs,
            for (final symbol in symbols) ...[
              _CollapsibleSymbol(
                key: ValueKey('pair-$symbol'),
                initiallyExpanded: initiallyExpanded,
                sides: bySymbol[symbol]!,
                currency: currency,
                closeArmed: symbolBreakevenCloseStatus?.call(symbol) != null,
                lockArmed: symbolBreakevenLockStatus?.call(symbol) != null,
                detail: _SymbolBlock(
                currency: currency,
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
                onSetSymbolBreakevenLock: onSetSymbolBreakevenLock,
                symbolBreakevenLockStatus: symbolBreakevenLockStatus?.call(
                  symbol,
                ),
                symbolBreakevenLockIntent: symbolBreakevenLockIntent,
                spread: spreadForSymbol?.call(symbol),
                tickValue: symbolInfoForSymbol?.call(symbol)?.tickValue,
                tickSize: symbolInfoForSymbol?.call(symbol)?.tickSize,
                tickInfoSourceProvided: symbolInfoForSymbol != null,
                onQuickAddAlert: onQuickAddAlert,
                onModifyTpLadder: onModifyTpLadder,
                tpLadderStatusFor: tpLadderStatusFor,
                onCloseByRank: onCloseByRank,
                onClosePair: onClosePair,
                ),
              ),
              if (symbol != symbols.last) const SizedBox(height: 4),
            ],
            AppSpacing.gapXs,
          ],
        ),
      ),
    );
  }
}

/// One symbol in [PairAveragesSection]: a single slim line per side
/// (side, lots, average entry, net P/L, armed-rule marks) that expands to the
/// full [_SymbolBlock] on tap.
///
/// The expanded view deliberately does not repeat the summary line -- the
/// detail block's own side header carries the same facts, and showing both
/// would print every figure twice.
class _CollapsibleSymbol extends StatefulWidget {
  const _CollapsibleSymbol({
    super.key,
    required this.initiallyExpanded,
    required this.sides,
    required this.currency,
    required this.closeArmed,
    required this.lockArmed,
    required this.detail,
  });

  final bool initiallyExpanded;
  final List<PositionSideAverage> sides;
  final String? currency;
  final bool closeArmed;
  final bool lockArmed;
  final Widget detail;

  @override
  State<_CollapsibleSymbol> createState() => _CollapsibleSymbolState();
}

class _CollapsibleSymbolState extends State<_CollapsibleSymbol> {
  late bool _expanded = widget.initiallyExpanded;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    if (_expanded) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: Alignment.centerRight,
            child: IconButton(
              icon: const Icon(Icons.expand_less),
              iconSize: 18,
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 28, minHeight: 24),
              tooltip: 'Show less',
              color: tokens.textSecondary,
              onPressed: () => setState(() => _expanded = false),
            ),
          ),
          widget.detail,
        ],
      );
    }
    return InkWell(
      borderRadius: context.shape.chipRadius,
      onTap: () => setState(() => _expanded = true),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: tokens.surface,
          borderRadius: context.shape.chipRadius,
          border: Border.all(color: tokens.border, width: AppStroke.hairline),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final side in widget.sides) _SlimSideLine(side: side, currency: widget.currency),
                ],
              ),
            ),
            if (widget.closeArmed)
              Padding(
                padding: const EdgeInsets.only(left: 4),
                child: Tooltip(
                  message: 'Close at profit is armed',
                  child: Icon(Icons.shield, size: 13, color: tokens.positive),
                ),
              ),
            if (widget.lockArmed)
              Padding(
                padding: const EdgeInsets.only(left: 4),
                child: Tooltip(
                  message: 'Move SL to breakeven is armed',
                  child: Icon(Icons.vertical_align_center, size: 13, color: tokens.positive),
                ),
              ),
            Icon(Icons.expand_more, size: 18, color: tokens.textSecondary),
          ],
        ),
      ),
    );
  }
}

/// `BUY  XAUUSD  0.30 lots · avg 4292.19          +12.40`, one line, with
/// the text ellipsizing and the P/L shrinking before anything wraps.
class _SlimSideLine extends StatelessWidget {
  const _SlimSideLine({required this.side, required this.currency});

  final PositionSideAverage side;
  final String? currency;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final isBuy = side.direction == OrderSide.buy;
    final sideColor = isBuy ? tokens.positive : tokens.negative;
    final net = side.netPnl;
    return SizedBox(
      height: 22,
      child: Row(
        children: [
          SizedBox(
            width: 30,
            child: Text(
              isBuy ? 'BUY' : 'SELL',
              style: theme.textTheme.labelSmall?.copyWith(color: sideColor, fontWeight: FontWeight.w800, fontSize: 10),
            ),
          ),
          Expanded(
            // Fixed-height row: shrink to fit rather than wrap or ellipsise.
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                '${side.symbol}   ${side.totalVolume.toStringAsFixed(2)} lots · avg '
                '${formatQuoteDistance(side.weightedAverageEntry)}',
                maxLines: 1,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontWeight: FontWeight.w600,
                  fontFeatures: AppTypography.numericFeatures,
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 110),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                formatSignedMoney(net, currency),
                maxLines: 1,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: tokens.pnl(net),
                  fontWeight: FontWeight.w700,
                  fontFeatures: AppTypography.numericFeatures,
                ),
              ),
            ),
          ),
        ],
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
    this.currency,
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
    this.onSetSymbolBreakevenLock,
    this.symbolBreakevenLockStatus,
    required this.symbolBreakevenLockIntent,
    this.spread,
    this.tickValue,
    this.tickSize,
    required this.tickInfoSourceProvided,
    this.onQuickAddAlert,
    this.onModifyTpLadder,
    this.tpLadderStatusFor,
    this.onCloseByRank,
    this.onClosePair,
  });

  /// Account currency, passed straight down to the per-side risk figures.
  final String? currency;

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
  final void Function(
    String symbol,
    bool enabled, {
    double? targetProfitMoney,
    double? flatFloor,
    double? spreadMult,
    double? pctOfPrice,
  })?
  onSetSymbolBreakevenClose;
  final SymbolBreakevenCloseStatus? symbolBreakevenCloseStatus;
  final Set<String> symbolBreakevenIntent;
  final EaSymbolBreakevenDefaults? symbolBreakevenDefaults;
  final void Function(String symbol, bool enabled, {double? thresholdMoney})?
  onSetSymbolBreakevenLock;
  final SymbolBreakevenLockStatus? symbolBreakevenLockStatus;
  final Set<String> symbolBreakevenLockIntent;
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
  final void Function(String symbol)? onCloseByRank;
  final void Function(String symbol)? onClosePair;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: context.shape.cardRadius,
        border: Border.all(color: tokens.border, width: AppStroke.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final side in sides) ...[
            _SideRow(
              currency: currency,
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
                  : 'Out of Basket Command Scope — turn this on in Settings > Risk & automation > '
                        'Basket Command Scope to modify hand-opened trades.',
              tickInfoSourceProvided: tickInfoSourceProvided,
              onQuickAddAlert: onQuickAddAlert == null
                  ? null
                  : () => onQuickAddAlert!(side),
            ),
            AppSpacing.gapSm,
          ],
          if (onCloseByRank != null)
            Align(
              alignment: Alignment.centerLeft,
              child: Tooltip(
                message: commandable
                    ? 'Close the highest or lowest entries on $symbol'
                    : 'Out of Basket Command Scope — turn this on in Settings > Risk & automation > '
                          'Basket Command Scope.',
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.low_priority, size: 16),
                  label: const Text('Close top / bottom…'),
                  onPressed: enabled && commandable ? () => onCloseByRank!(symbol) : null,
                ),
              ),
            ),
          if (onClosePair != null)
            Align(
              alignment: Alignment.centerLeft,
              child: Tooltip(
                message: commandable
                    ? 'Close every $symbol position this panel counts'
                    : 'Out of Basket Command Scope — turn this on in Settings > Risk & automation > '
                          'Basket Command Scope.',
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.close, size: 16),
                  label: Text('Close $symbol…'),
                  onPressed: enabled && commandable ? () => onClosePair!(symbol) : null,
                ),
              ),
            ),
          if (onSetSymbolBreakevenClose != null)
            SymbolBreakevenCloseControl(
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
              symbolBreakevenDefaults: symbolBreakevenDefaults,
              onSetArmed:
                  (
                    armed, {
                    targetProfitMoney,
                    flatFloor,
                    spreadMult,
                    pctOfPrice,
                  }) => onSetSymbolBreakevenClose!(
                    symbol,
                    armed,
                    targetProfitMoney: targetProfitMoney,
                    flatFloor: flatFloor,
                    spreadMult: spreadMult,
                    pctOfPrice: pctOfPrice,
                  ),
            ),
          if (onSetSymbolBreakevenLock != null)
            SymbolBreakevenLockControl(
              symbol: symbol,
              enabled: enabled && commandable,
              outOfScope: !commandable,
              status: symbolBreakevenLockStatus,
              intendedArmed: symbolBreakevenLockIntent.contains(symbol),
              onSetArmed: (armed, {thresholdMoney}) => onSetSymbolBreakevenLock!(
                symbol,
                armed,
                thresholdMoney: thresholdMoney,
              ),
            ),
        ],
      ),
    );
  }
}

class _SideRow extends StatelessWidget {
  const _SideRow({
    this.currency,
    required this.side,
    required this.enabled,
    this.onModify,
    this.onModifyTpLadder,
    this.tpLadderStatus,
    this.modifyDisabledReason,
    required this.tickInfoSourceProvided,
    this.onQuickAddAlert,
  });

  /// Account currency for the risk/profit figures below.
  final String? currency;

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
        borderRadius: context.shape.chipRadius,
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
              borderRadius: context.shape.chipRadius,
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
                                  text: 'Risk ${formatMoney(side.riskToSlUsd!, currency)} to SL'
                                      '${_pendingSuffix(side.pendingCount, side.pendingRiskToSlUsd, side.totalRiskToSlUsd, currency)}',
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
                                  text: 'Profit ${formatMoney(side.profitToTpUsd!, currency)} to TP'
                                      '${_pendingSuffix(side.pendingCount, side.pendingProfitToTpUsd, side.totalProfitToTpUsd, currency)}',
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

/// "\n+$X if N pending fill → $TOTAL grid" under an open-legs risk/profit
/// figure; empty when no resting order adds anything.
String _pendingSuffix(int count, double? pendingUsd, double? totalUsd, String? currency) {
  if (count <= 0 || pendingUsd == null || totalUsd == null) return '';
  return '\n+${formatMoney(pendingUsd, currency)} if $count pending fill '
      '→ ${formatMoney(totalUsd, currency)} grid';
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
/// Named "Close at profit", verb first, because the old label "Breakeven
/// auto-close" read to traders as the far more common meaning of
/// "breakeven" in trading -- MOVE THE STOP TO ENTRY. This rule does not touch
/// a stop loss: `SymbolBreakevenCloseManager::Update` calls
/// `CloseAllPositionsForSymbol` and nothing else. To MOVE a stop instead, see
/// [SymbolBreakevenLockControl] (this symbol only) or Global Basket
/// Breakeven / Grid Breakeven Lock (whole basket / grid legs).
///
/// The trigger is `max(the trader's own $ target, the EA's slippage buffer)`
/// -- the buffer alone was the whole story before [targetProfitMoney]
/// existed, and stays a FLOOR under the trader's own number so a target set
/// too low can never cause a below-cost close. [status] is read live from
/// BASKET_STATUS, never from local state -- see
/// [PairAveragesSection.symbolBreakevenCloseStatus].
class SymbolBreakevenCloseControl extends StatefulWidget {
  const SymbolBreakevenCloseControl({
    super.key,
    required this.symbol,
    required this.enabled,
    this.outOfScope = false,
    required this.status,
    required this.intendedArmed,
    required this.netPnl,
    required this.previewBuffer,
    required this.symbolBreakevenDefaults,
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

  /// What the buffer FLOOR would be if armed right now, or null when the
  /// figure cannot be computed honestly. See [symbolCloseBufferPreview]. The
  /// trader's own target (entered in this control) can only raise the
  /// trigger above this, never below it.
  final double? previewBuffer;

  /// The EA's own compiled buffer terms, shown as hint text on the advanced
  /// override fields below so a trader typing a new flatFloor/spreadMult/
  /// pctOfPrice can see what they're actually replacing. Null on an EA build
  /// that doesn't report them -- the hints then just read "—".
  final EaSymbolBreakevenDefaults? symbolBreakevenDefaults;

  final void Function(
    bool armed, {
    double? targetProfitMoney,
    double? flatFloor,
    double? spreadMult,
    double? pctOfPrice,
  })
  onSetArmed;

  @override
  State<SymbolBreakevenCloseControl> createState() => _SymbolBreakevenCloseControlState();
}

class _SymbolBreakevenCloseControlState extends State<SymbolBreakevenCloseControl> {
  late final TextEditingController _targetController = TextEditingController(
    text: widget.status?.targetProfitMoney?.toStringAsFixed(2) ?? '',
  );
  // Buffer overrides: blank means "use the EA's own live default", so unlike
  // _targetController these are NEVER pre-filled with the compiled default
  // itself -- only seeded from what's actually currently armed, same as
  // _targetController's own seeding.
  late final TextEditingController _flatFloorController = TextEditingController(
    text: widget.status?.flatFloor.toStringAsFixed(2) ?? '',
  );
  late final TextEditingController _spreadMultController = TextEditingController(
    text: widget.status?.spreadMult.toStringAsFixed(2) ?? '',
  );
  late final TextEditingController _pctOfPriceController = TextEditingController(
    text: widget.status?.pctOfPrice.toStringAsFixed(4) ?? '',
  );
  String? _error;
  String? _flatFloorError;
  String? _spreadMultError;
  String? _pctOfPriceError;

  @override
  void dispose() {
    _targetController.dispose();
    _flatFloorController.dispose();
    _spreadMultController.dispose();
    _pctOfPriceController.dispose();
    super.dispose();
  }

  void _toggle(bool armed) {
    if (!armed) {
      setState(() {
        _error = null;
        _flatFloorError = null;
        _spreadMultError = null;
        _pctOfPriceError = null;
      });
      widget.onSetArmed(false);
      return;
    }
    double? target;
    final text = _targetController.text.trim();
    if (text.isNotEmpty) {
      target = double.tryParse(text);
      if (target == null || target < 0) {
        setState(() => _error = 'Enter a positive amount, or leave blank for buffer-only');
        return;
      }
    }

    double? flatFloor;
    final flatFloorText = _flatFloorController.text.trim();
    if (flatFloorText.isNotEmpty) {
      flatFloor = double.tryParse(flatFloorText);
      if (flatFloor == null || flatFloor <= 0) {
        setState(
          () => _flatFloorError = 'Must be greater than 0, or leave blank for the EA default',
        );
        return;
      }
    }

    double? spreadMult;
    final spreadMultText = _spreadMultController.text.trim();
    if (spreadMultText.isNotEmpty) {
      spreadMult = double.tryParse(spreadMultText);
      if (spreadMult == null || spreadMult < 0 || spreadMult > 20) {
        setState(
          () => _spreadMultError = 'Enter 0–20, or leave blank for the EA default',
        );
        return;
      }
    }

    double? pctOfPrice;
    final pctOfPriceText = _pctOfPriceController.text.trim();
    if (pctOfPriceText.isNotEmpty) {
      pctOfPrice = double.tryParse(pctOfPriceText);
      if (pctOfPrice == null || pctOfPrice < 0 || pctOfPrice > 0.05) {
        setState(
          () => _pctOfPriceError = 'Enter 0–0.05 (5%), or leave blank for the EA default',
        );
        return;
      }
    }

    setState(() {
      _error = null;
      _flatFloorError = null;
      _spreadMultError = null;
      _pctOfPriceError = null;
    });
    widget.onSetArmed(
      true,
      targetProfitMoney: target,
      flatFloor: flatFloor,
      spreadMult: spreadMult,
      pctOfPrice: pctOfPrice,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final status = widget.status;
    final armed = status != null;
    // The arm was asked for, the EA is not running it, and the symbol still
    // has positions -- so this is not the one-shot rule having fired.
    final armLost = symbolBreakevenArmLost(
      intendedArmed: widget.intendedArmed,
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
              borderRadius: context.shape.chipRadius,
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
                            'Close at profit',
                            style: theme.textTheme.labelMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(width: 4),
                          FeatureInfoIcon(
                            title: 'Close ${widget.symbol} at profit',
                            explanation:
                                'This CLOSES every ${widget.symbol} position — it does not move your '
                                'stop loss. Nothing about your stops changes when you arm it.\n\n'
                                'It fires once the symbol\'s combined profit (price, swap and commission '
                                'together) reaches the LARGER of two numbers: the \$ target you type '
                                'below, and the EA\'s own slippage buffer (the largest of a flat floor, '
                                'the real cost of crossing the spread on every leg, and a percentage of '
                                'what the position is worth). Your target can only raise the trigger '
                                'above the buffer, never lower it below — a target set too low is '
                                'quietly ignored in favour of the buffer, so a close can never happen '
                                'below cost.\n\n'
                                'Leave the target blank to arm buffer-only, same as before this field '
                                'existed.\n\n'
                                'The buffer exists because a basket reading exactly \$0.00 can still '
                                'settle below zero: price moves between checks, closing orders fill '
                                'one at a time, and closing-side commission is not always fully '
                                'accrued yet. It makes a loss on the close unlikely and bounded — it '
                                'does not guarantee one is impossible. A large enough gap in price '
                                'can still slip past it.\n\n'
                                'To MOVE stops to breakeven instead, use Move SL to breakeven below '
                                '(this symbol only), Global Basket Breakeven (Positions → Basket '
                                'Control) for the whole basket, or Settings → Risk & automation → Grid '
                                'Breakeven Lock for Strategy X grid legs.\n\n'
                                'Arming lives in the EA\'s memory only. If the EA restarts, is '
                                'recompiled or is reattached to the chart, this switches itself off '
                                'and you will need to arm it again.',
                          ),
                        ],
                      ),
                      if (widget.outOfScope && !armed)
                        Text(
                          'Out of Basket Command Scope — turn this on in Settings > Risk & automation > '
                          'Basket Command Scope, or these stay hand-managed.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.error,
                          ),
                        )
                      else if (armed)
                        Text(
                          status.distanceToTrigger > 0
                              ? 'Closes at ${status.effectiveThreshold.toStringAsFixed(2)}'
                                    '${status.targetProfitMoney != null && status.targetProfitMoney! > status.buffer ? ' (your target)' : ' (buffer)'}'
                                    ' · net ${status.net.toStringAsFixed(2)} · '
                                    '${status.distanceToTrigger.toStringAsFixed(2)} to go'
                              : 'Net ${status.net.toStringAsFixed(2)} · trigger cleared, closing shortly',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        )
                      else if (widget.previewBuffer != null)
                        // Said BEFORE arming, which is the whole point: the live
                        // buffer only ever appeared once the rule was already
                        // running, so the size of the threshold was a surprise.
                        Text(
                          'Not armed — buffer floor ≈ ${widget.previewBuffer!.toStringAsFixed(2)} · '
                          'net ${widget.netPnl.toStringAsFixed(2)}',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        )
                      else
                        // No figure rather than a guessed one: either this EA
                        // build doesn't report its buffer settings or the
                        // symbol's tick meta hasn't streamed yet.
                        Text(
                          'Not armed — the buffer floor scales with position size, not a few '
                          'dollars. Arm to see the exact figure.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.outline,
                          ),
                        ),
                    ],
                  ),
                ),
                Switch(
                  value: armed,
                  onChanged: widget.enabled ? _toggle : null,
                ),
              ],
            ),
          ),
          AppSpacing.gapXs,
          SizedBox(
            width: 160,
            child: TextField(
              controller: _targetController,
              enabled: widget.enabled && !armed,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                labelText: 'Target (\$, optional)',
                errorText: _error,
                isDense: true,
              ),
            ),
          ),
          AppSpacing.gapXs,
          ColorAccentExpansionPanel(
            accent: tokens.negative,
            icon: Icons.tune,
            title: 'Advanced: override safety buffer',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Lowering these reduces the EA\'s slippage-loss safety margin on '
                  'close, and can let the close fire at a lower profit than the '
                  'default buffer would allow. Leave a field blank to keep the '
                  'EA\'s own default (shown as the hint).',
                  style: theme.textTheme.bodySmall?.copyWith(color: tokens.negative),
                ),
                AppSpacing.gapXs,
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.xs,
                  children: [
                    SizedBox(
                      width: 160,
                      child: TextField(
                        controller: _flatFloorController,
                        enabled: widget.enabled && !armed,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(
                          labelText: 'Flat floor (\$)',
                          hintText: widget.symbolBreakevenDefaults?.flatFloor
                                  .toStringAsFixed(2) ??
                              '—',
                          errorText: _flatFloorError,
                          isDense: true,
                        ),
                      ),
                    ),
                    SizedBox(
                      width: 160,
                      child: TextField(
                        controller: _spreadMultController,
                        enabled: widget.enabled && !armed,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(
                          labelText: 'Spread mult. (0–20)',
                          hintText: widget.symbolBreakevenDefaults?.spreadMult
                                  .toStringAsFixed(2) ??
                              '—',
                          errorText: _spreadMultError,
                          isDense: true,
                        ),
                      ),
                    ),
                    SizedBox(
                      width: 160,
                      child: TextField(
                        controller: _pctOfPriceController,
                        enabled: widget.enabled && !armed,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: InputDecoration(
                          labelText: '% of price (0–0.05)',
                          hintText: widget.symbolBreakevenDefaults?.pctOfPrice
                                  .toStringAsFixed(4) ??
                              '—',
                          errorText: _pctOfPriceError,
                          isDense: true,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (armLost) ...[
            AppSpacing.gapXs,
            _ArmLostNotice(
              symbol: widget.symbol,
              enabled: widget.enabled,
              onRearm: () => _toggle(true),
            ),
          ],
        ],
      ),
    );
  }
}

/// Arm/disarm switch for Symbol Breakeven SL-Lock, sitting alongside
/// [SymbolBreakevenCloseControl] under one symbol's sides.
///
/// A DIFFERENT mechanism from Close at profit: this one only MOVES the stop
/// loss of this symbol's winning legs to their own fee-inclusive breakeven
/// price -- it never closes a position. Scoped to this ONE symbol, unlike
/// Global Basket Breakeven (Positions → Basket Control), which sums every
/// symbol's profit against one basket-wide threshold and only moves stops
/// too. There is no slippage buffer here -- a pure SL move has no closing
/// cost to guard against -- so [thresholdMoney] is required to arm.
///
/// Unlike Close at profit, arming does not vanish once it fires: the
/// position is still open afterward, so [status]'s `locked` flag stays true
/// and reported rather than the symbol dropping out of BASKET_STATUS.
class SymbolBreakevenLockControl extends StatefulWidget {
  const SymbolBreakevenLockControl({
    super.key,
    required this.symbol,
    required this.enabled,
    this.outOfScope = false,
    required this.status,
    required this.intendedArmed,
    required this.onSetArmed,
  });

  final String symbol;
  final bool enabled;

  /// Same meaning as [SymbolBreakevenCloseControl.outOfScope] --
  /// LockAllWinningLegsToBreakeven is gated by the same IsCommandableMagic
  /// scope.
  final bool outOfScope;
  final SymbolBreakevenLockStatus? status;

  /// Whether this app ASKED for the symbol to be armed. Compared against
  /// [status] to detect an arm the EA is not running.
  final bool intendedArmed;

  final void Function(bool armed, {double? thresholdMoney}) onSetArmed;

  @override
  State<SymbolBreakevenLockControl> createState() => _SymbolBreakevenLockControlState();
}

class _SymbolBreakevenLockControlState extends State<SymbolBreakevenLockControl> {
  late final TextEditingController _thresholdController = TextEditingController(
    text: widget.status?.thresholdMoney.toStringAsFixed(2) ?? '',
  );
  String? _error;

  @override
  void dispose() {
    _thresholdController.dispose();
    super.dispose();
  }

  void _toggle(bool armed) {
    if (!armed) {
      setState(() => _error = null);
      widget.onSetArmed(false);
      return;
    }
    final threshold = double.tryParse(_thresholdController.text.trim());
    if (threshold == null || threshold <= 0) {
      setState(() => _error = 'Enter a positive amount first');
      return;
    }
    setState(() => _error = null);
    widget.onSetArmed(true, thresholdMoney: threshold);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final status = widget.status;
    final armed = status != null;
    final armLost = symbolBreakevenArmLost(
      intendedArmed: widget.intendedArmed,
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
              borderRadius: context.shape.chipRadius,
              border: Border.all(
                color: tokens.border,
                width: AppStroke.hairline,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.vertical_align_center,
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
                            'Move SL to breakeven',
                            style: theme.textTheme.labelMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(width: 4),
                          FeatureInfoIcon(
                            title: 'Move ${widget.symbol} SL to breakeven',
                            explanation:
                                'This MOVES the stop loss of every winning ${widget.symbol} leg to its '
                                'own fee-inclusive breakeven price — it does not close anything. '
                                'Nothing about your positions closes when this fires.\n\n'
                                'It fires once ${widget.symbol}\'s combined profit (price, swap and '
                                'commission together) reaches the \$ amount you set below. There is no '
                                'slippage buffer here — unlike Close at profit, a stop-loss move has no '
                                'closing cost to guard against, so the amount you enter is the exact '
                                'trigger.\n\n'
                                'Scoped to this symbol only. Global Basket Breakeven (Positions → '
                                'Basket Control) is the equivalent whole-basket version, summing every '
                                'symbol\'s profit against one shared threshold. Grid legs with Grid '
                                'Breakeven Lock enabled (Settings → Risk & automation) are left alone by both.\n\n'
                                'Unlike Close at profit, this does not disarm once it fires — the '
                                'position is still open afterward, so it keeps showing as locked until '
                                'you turn it off or the position closes.\n\n'
                                'Arming lives in the EA\'s memory only. If the EA restarts, is '
                                'recompiled or is reattached to the chart, this switches itself off '
                                'and you will need to arm it again.',
                          ),
                        ],
                      ),
                      if (widget.outOfScope && !armed)
                        Text(
                          'Out of Basket Command Scope — turn this on in Settings > Risk & automation > '
                          'Basket Command Scope, or these stay hand-managed.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.error,
                          ),
                        )
                      else if (armed && status.locked)
                        Text(
                          'SL locked at ${status.thresholdMoney.toStringAsFixed(2)} · '
                          'net ${status.net.toStringAsFixed(2)} — still watching',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: tokens.positive,
                          ),
                        )
                      else if (armed)
                        Text(
                          'Locks SL at ${status.thresholdMoney.toStringAsFixed(2)} · '
                          'net ${status.net.toStringAsFixed(2)} · '
                          '${status.distanceToTrigger.toStringAsFixed(2)} to go',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        )
                      else
                        Text(
                          'Not armed — enter a \$ amount to lock SL once this symbol reaches it.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.outline,
                          ),
                        ),
                    ],
                  ),
                ),
                Switch(
                  value: armed,
                  onChanged: widget.enabled ? _toggle : null,
                ),
              ],
            ),
          ),
          AppSpacing.gapXs,
          SizedBox(
            width: 160,
            child: TextField(
              controller: _thresholdController,
              enabled: widget.enabled && !armed,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                labelText: 'Lock SL at (\$)',
                errorText: _error,
                isDense: true,
              ),
            ),
          ),
          if (armLost) ...[
            AppSpacing.gapXs,
            _ArmLostNotice(
              symbol: widget.symbol,
              enabled: widget.enabled,
              onRearm: () => _toggle(true),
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

/// Shows [control] in a bottom sheet under [title] -- the shell both
/// per-position breakeven sheets (Close at profit, Move SL to breakeven)
/// share. [control] is a builder, not a widget, so the caller can rebuild it
/// from live state: the arm status arrives on the next BASKET_STATUS after
/// the switch is flipped, and a snapshot taken at open time would never show
/// it.
Future<void> showBreakevenControlSheet(
  BuildContext context, {
  required String title,
  required WidgetBuilder control,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (sheetContext) => Padding(
      padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(sheetContext).viewInsets.bottom + 16),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(sheetContext).textTheme.titleMedium),
            Builder(builder: control),
          ],
        ),
      ),
    ),
  );
}
