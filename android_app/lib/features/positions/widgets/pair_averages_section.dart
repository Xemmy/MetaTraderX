import 'package:flutter/material.dart';

import '../../../core/models/basket_status.dart';
import '../../../core/models/ea_config.dart';
import '../../../core/models/execute_order.dart';
import '../../../core/models/symbol_info.dart';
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
  });

  final List<BasketPosition> positions;

  /// Names whose positions these are. Managed and hand-opened are rendered as
  /// separate sections rather than pooled, matching the split the rest of the
  /// app keeps (totalFloatingPnl deliberately excludes hand-opened trades).
  final String title;

  /// Opens the SL/TP editor scoped to this symbol AND side. Null hides the
  /// control -- hand-opened positions are reported read-only, and every EA
  /// write path refuses them.
  final void Function(String symbol, OrderSide side)? onModifySide;

  final bool enabled;

  /// Arms/disarms Symbol Breakeven Auto-Close for one symbol. Null hides the
  /// control entirely -- same reasoning as [onModifySide]: hand-opened
  /// positions get no EA write path, so the unmanaged section never passes
  /// this.
  final void Function(String symbol, bool enabled)? onSetSymbolBreakevenClose;

  /// Live armed/net/buffer for one symbol, read straight from the EA's own
  /// BASKET_STATUS broadcast rather than mirrored client state -- see
  /// [SymbolBreakevenCloseStatus]'s own doc comment for why. Returns null
  /// when the symbol isn't currently armed.
  final SymbolBreakevenCloseStatus? Function(String symbol)? symbolBreakevenCloseStatus;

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

  @override
  Widget build(BuildContext context) {
    final averages = averagesBySymbolAndSide(positions);
    if (averages.isEmpty) return const SizedBox.shrink();

    final bySymbol = <String, List<PositionSideAverage>>{};
    for (final side in averages) {
      bySymbol.putIfAbsent(side.symbol, () => []).add(side);
    }
    final symbols = bySymbol.keys.toList();

    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.functions, size: 16, color: theme.colorScheme.primary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(title, style: theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700)),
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
                  example: 'Bought 1.00 lot at 20 and 2.00 lots at 10:\n'
                      '  (20 x 1 + 10 x 2) / 3 = 13.333\n'
                      'Not 15 — the 10 carries twice the size.',
                ),
              ],
            ),
            const SizedBox(height: 4),
            for (final symbol in symbols) ...[
              for (final side in bySymbol[symbol]!) ...[
                _SideRow(
                  side: side,
                  enabled: enabled,
                  onModify: onModifySide == null
                      ? null
                      : () => onModifySide!(side.symbol, side.direction),
                  onQuickAddAlert: onQuickAddAlert == null ? null : () => onQuickAddAlert!(side),
                ),
                const SizedBox(height: 4),
              ],
              if (onSetSymbolBreakevenClose != null)
                _SymbolBreakevenCloseControl(
                  symbol: symbol,
                  enabled: enabled,
                  status: symbolBreakevenCloseStatus?.call(symbol),
                  intendedArmed: symbolBreakevenIntent.contains(symbol),
                  // Both sides pooled, matching the EA: its rule closes every
                  // position on the symbol and sizes the buffer over all of
                  // them, regardless of direction.
                  netPnl: bySymbol[symbol]!.fold<double>(0, (sum, side) => sum + side.netPnl),
                  previewBuffer: symbolCloseBufferPreview(
                    spread: spreadForSymbol?.call(symbol),
                    tickValue: symbolInfoForSymbol?.call(symbol)?.tickValue,
                    tickSize: symbolInfoForSymbol?.call(symbol)?.tickSize,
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
              if (symbol != symbols.last) const Divider(height: 18),
            ],
            const SizedBox(height: 6),
          ],
        ),
      ),
    );
  }
}

class _SideRow extends StatelessWidget {
  const _SideRow({required this.side, required this.enabled, this.onModify, this.onQuickAddAlert});

  final PositionSideAverage side;
  final bool enabled;
  final VoidCallback? onModify;
  final VoidCallback? onQuickAddAlert;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final isBuy = side.direction == OrderSide.buy;
    final sideColor = isBuy ? tokens.positive : tokens.negative;
    final distance = side.distanceToBreakeven;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: sideColor.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                isBuy ? 'BUY' : 'SELL',
                style: theme.textTheme.labelSmall?.copyWith(color: sideColor, fontWeight: FontWeight.w700),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '${side.symbol}  ·  ${side.totalVolume.toStringAsFixed(2)} lots'
                '${side.legCount > 1 ? ' over ${side.legCount} fills' : ''}',
                style: theme.textTheme.bodyMedium,
              ),
            ),
            if (onQuickAddAlert != null)
              IconButton(
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                tooltip: 'Add a P&L alert for this side',
                icon: const Icon(Icons.add_alert_outlined),
                onPressed: onQuickAddAlert,
              ),
            if (onModify != null)
              IconButton(
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                tooltip: 'Set SL/TP for these ${isBuy ? 'buys' : 'sells'}',
                icon: const Icon(Icons.tune),
                onPressed: enabled ? onModify : null,
              ),
          ],
        ),
        const SizedBox(height: 2),
        Text(
          'Average entry ${formatQuoteDistance(side.weightedAverageEntry)}',
          style: theme.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w700),
        ),
        if (distance != null) ...[
          const SizedBox(height: 2),
          Text(
            distance > 0
                ? '${formatQuoteDistance(distance)} still to go — price must '
                    '${isBuy ? 'rise' : 'fall'} that far to reach it'
                : 'Past it by ${formatQuoteDistance(distance.abs())}',
            style: theme.textTheme.bodySmall?.copyWith(
              color: distance > 0 ? theme.colorScheme.onSurfaceVariant : tokens.positive,
            ),
          ),
        ],
        const SizedBox(height: 2),
        // The cost line. Reaching the average entry clears the PRICE
        // difference only -- MT5's POSITION_PROFIT excludes swap and
        // commission, so a side sitting exactly on its average is still down
        // by these. Shown beside the figure rather than folded into it, the
        // same way bankedCost sits beside a rescue's banked profit.
        Text(
          side.costs != 0
              ? 'P/L ${side.grossPnl.toStringAsFixed(2)} on price, '
                  '${side.costs.toStringAsFixed(2)} in swap and commission '
                  '→ ${side.netPnl.toStringAsFixed(2)} net'
              : 'P/L ${side.netPnl.toStringAsFixed(2)}',
          style: theme.textTheme.bodySmall?.copyWith(
            color: side.isNetPositive ? tokens.positive : theme.colorScheme.error,
            fontWeight: FontWeight.w600,
          ),
        ),
        if (side.excludedLegs > 0) ...[
          const SizedBox(height: 2),
          // Never present a partial average as the whole one.
          Text(
            'Average covers ${side.legCount - side.excludedLegs} of ${side.legCount} fills — '
            'this EA build does not report an entry price for the ${side.excludedLegs == 1 ? 'other' : 'others'}.',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
          ),
        ],
      ],
    );
  }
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
    required this.status,
    required this.intendedArmed,
    required this.netPnl,
    required this.previewBuffer,
    required this.onSetArmed,
  });

  final String symbol;
  final bool enabled;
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
    final armed = status != null;
    // The arm was asked for, the EA is not running it, and the symbol still
    // has positions -- so this is not the one-shot rule having fired.
    final armLost = symbolBreakevenArmLost(
      intendedArmed: intendedArmed,
      eaReportsArmed: armed,
      hasOpenPositions: true,
    );

    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          'Close at breakeven',
                          style: theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w600),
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
                    if (armed)
                      Text(
                        status!.distanceToTrigger > 0
                            ? 'Closes at ${status!.buffer.toStringAsFixed(2)} · '
                                'net ${status!.net.toStringAsFixed(2)} · '
                                '${status!.distanceToTrigger.toStringAsFixed(2)} to go'
                            : 'Net ${status!.net.toStringAsFixed(2)} · buffer cleared, closing shortly',
                        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                      )
                    else if (previewBuffer != null)
                      // Said BEFORE arming, which is the whole point: the live
                      // buffer only ever appeared once the rule was already
                      // running, so the size of the threshold was a surprise.
                      Text(
                        'Not armed — would close at ≈ ${previewBuffer!.toStringAsFixed(2)} · '
                        'net ${netPnl.toStringAsFixed(2)}',
                        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                      )
                    else
                      // No figure rather than a guessed one: either this EA
                      // build doesn't report its buffer settings or the
                      // symbol's tick meta hasn't streamed yet.
                      Text(
                        'Not armed — the trigger scales with position size, not a few dollars. '
                        'Arm to see the exact figure.',
                        style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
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
          if (armLost) ...[
            const SizedBox(height: 4),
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
  const _ArmLostNotice({required this.symbol, required this.enabled, required this.onRearm});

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
              style: theme.textTheme.bodySmall?.copyWith(color: accent, fontWeight: FontWeight.w600),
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
