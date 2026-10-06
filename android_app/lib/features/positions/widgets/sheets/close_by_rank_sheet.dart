import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/models/basket_status.dart';
import '../../../../core/models/execute_order.dart';
import '../../../../core/network/connection_status.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/theme/theme_context.dart';
import '../../../../core/utils/format_money.dart';
import '../../../../core/utils/price_format.dart';
import '../../../../core/utils/rank_legs.dart';
import '../../../../widgets/confirm_destructive_action.dart';
import '../../../dashboard/providers/dashboard_providers.dart';

/// Opens [CloseByRankSheet] for one symbol, bound to the LIVE basket so the
/// preview re-ranks as BASKET_STATUS streams in. [managed] picks the same
/// provenance the calling Averages section shows -- EA-managed and
/// hand-opened legs are never pooled on the Positions tab.
Future<void> showCloseByRankSheet(BuildContext context, {required String symbol, required bool managed}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (sheetContext) => Consumer(
      builder: (_, ref, __) {
        final state = ref.watch(dashboardProvider);
        final status = state.basketStatus;
        final legs = (status?.positions ?? const <BasketPosition>[])
            .where((p) => p.symbol == symbol && p.isManaged == managed)
            .toList();
        return CloseByRankSheet(
          symbol: symbol,
          legs: legs,
          currency: state.currency,
          enabled: state.connectionStatus == WebSocketConnectionStatus.connected,
          canCommand: (p) => status?.canCommand(p) ?? false,
          onClose: (tickets, reason) {
            ref.read(dashboardProvider.notifier).closePositions(tickets, reason: reason);
            Navigator.of(sheetContext).pop();
          },
        );
      },
    ),
  );
}

/// "Close Top / Bottom N" for one pair: rank one side's legs by ENTRY PRICE
/// and fully close the N at the chosen end.
///
/// Example -- XAUUSD buys 1.00 @ 4444, 0.50 @ 4440, 0.50 @ 4439: Top 1 is
/// the 1.00 @ 4444; Top 2 adds the 0.50 @ 4440; Bottom 1 is the 4439.
///
/// This is deliberately NOT Scale Out. Scale Out trims every leg by the same
/// percent and keeps the basket's shape; this removes whole legs from one
/// end of the ladder, which changes the average entry of what stays open.
///
/// The exact tickets shown in the preview are what get sent
/// (CLOSE_POSITIONS) -- the EA never re-ranks, so a leg that fills while
/// this sheet is open can never be closed without the trader seeing it.
class CloseByRankSheet extends StatefulWidget {
  const CloseByRankSheet({
    super.key,
    required this.symbol,
    required this.legs,
    required this.currency,
    required this.enabled,
    required this.canCommand,
    required this.onClose,
  });

  final String symbol;

  /// Every leg of [symbol] in the caller's provenance, both sides.
  final List<BasketPosition> legs;
  final String? currency;
  final bool enabled;

  /// Whether the EA's Basket Command Scope reaches this leg
  /// ([BasketStatus.canCommand]). A picked leg outside it blocks the action
  /// rather than being silently dropped -- dropping it would close a
  /// different set than "Top N" promised.
  final bool Function(BasketPosition) canCommand;

  /// Receives the confirmed tickets and a short log label.
  final void Function(List<int> tickets, String reason) onClose;

  @override
  State<CloseByRankSheet> createState() => _CloseByRankSheetState();
}

class _CloseByRankSheetState extends State<CloseByRankSheet> {
  OrderSide? _side;
  RankEnd _end = RankEnd.top;
  int _count = 1;
  final _countController = TextEditingController(text: '1');
  final _countFocus = FocusNode();

  @override
  void dispose() {
    _countController.dispose();
    _countFocus.dispose();
    super.dispose();
  }

  /// Quick picks: 1, half (rounded up) and all, de-duplicated.
  List<(String, int)> _presets(int n) {
    final seen = <int>{};
    return [
      for (final e in [('1', 1), ('Half', (n + 1) ~/ 2), ('All', n)])
        if (seen.add(e.$2)) e,
    ];
  }

  void _setCount(int v, int max) {
    final c = v.clamp(1, max);
    _countFocus.unfocus();
    _countController.text = '$c';
    setState(() => _count = c);
  }

  /// Typing: an empty field is allowed mid-edit; out-of-range numbers clamp
  /// (and the field is rewritten so what is shown is what is picked).
  void _onTyped(String v, int max) {
    final n = int.tryParse(v);
    if (n == null || max == 0) return;
    final c = n.clamp(1, max);
    if (c != n) {
      _countController.value = TextEditingValue(
        text: '$c',
        selection: TextSelection.collapsed(offset: '$c'.length),
      );
    }
    setState(() => _count = c);
  }

  List<OrderSide> get _sidesPresent => [
    for (final s in OrderSide.values)
      if (widget.legs.any((p) => p.direction == s)) s,
  ];

  OrderSide? _effectiveSide() {
    final sides = _sidesPresent;
    if (sides.isEmpty) return null;
    if (_side != null && sides.contains(_side)) return _side;
    // Default to the side with more legs -- the one a grid is actually on.
    int countOf(OrderSide s) => widget.legs.where((p) => p.direction == s).length;
    return sides.reduce((a, b) => countOf(b) > countOf(a) ? b : a);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final side = _effectiveSide();
    final unrankable = unrankableCount(widget.legs);
    final ladder = side == null ? const <BasketPosition>[] : rankableLegs(widget.legs, side);
    final count = _count.clamp(ladder.isEmpty ? 0 : 1, ladder.length);
    if (!_countFocus.hasFocus && _countController.text != '$count' && ladder.isNotEmpty) {
      _countController.text = '$count';
    }
    final picked = side == null
        ? const <BasketPosition>[]
        : pickByRank(widget.legs, side: side, end: _end, count: count);
    final outOfScope = picked.where((p) => !widget.canCommand(p)).length;
    final pickedLots = picked.fold<double>(0, (sum, p) => sum + (p.volume ?? 0));
    final pickedNet = netPnlOf(picked);

    String? blockedReason;
    if (unrankable > 0) {
      blockedReason =
          'This EA build does not report an entry price for $unrankable leg(s), so the '
          'ladder would be incomplete. Update the EA to use this.';
    } else if (ladder.isEmpty) {
      blockedReason = 'No open ${widget.symbol} positions.';
    } else if (outOfScope > 0) {
      blockedReason =
          '$outOfScope of the picked leg(s) are outside the Basket Command Scope — '
          'widen it in Settings > EA Tuning > Basket Command Scope.';
    }
    final canSubmit = widget.enabled && blockedReason == null && picked.isNotEmpty;

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.of(context).viewInsets.bottom),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Close top / bottom — ${widget.symbol}', style: theme.textTheme.titleMedium),
              const SizedBox(height: 4),
              Text(
                'Ranks this pair\'s positions by entry price and fully closes the ones at the end you pick. '
                'Unlike Scale Out, the positions left open keep their full size.',
                style: theme.textTheme.bodySmall?.copyWith(color: tokens.textSecondary),
              ),
              const SizedBox(height: 12),
              if (_sidesPresent.length > 1) ...[
                SegmentedButton<OrderSide>(
                  segments: const [
                    ButtonSegment(value: OrderSide.buy, label: Text('Buys')),
                    ButtonSegment(value: OrderSide.sell, label: Text('Sells')),
                  ],
                  selected: {side!},
                  onSelectionChanged: (s) => setState(() => _side = s.first),
                ),
                const SizedBox(height: 8),
              ],
              SegmentedButton<RankEnd>(
                segments: const [
                  ButtonSegment(value: RankEnd.top, label: Text('Top (highest entry)')),
                  ButtonSegment(value: RankEnd.bottom, label: Text('Bottom (lowest entry)')),
                ],
                selected: {_end},
                onSelectionChanged: (s) => setState(() => _end = s.first),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  const Text('How many'),
                  const Spacer(),
                  IconButton(
                    tooltip: 'One fewer',
                    icon: const Icon(Icons.remove),
                    onPressed: count > 1 ? () => _setCount(count - 1, ladder.length) : null,
                  ),
                  SizedBox(
                    width: 64,
                    child: TextField(
                      controller: _countController,
                      focusNode: _countFocus,
                      enabled: ladder.isNotEmpty,
                      textAlign: TextAlign.center,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      style: theme.textTheme.titleSmall?.copyWith(fontFeatures: AppTypography.numericFeatures),
                      decoration: const InputDecoration(isDense: true, border: OutlineInputBorder()),
                      onChanged: (v) => _onTyped(v, ladder.length),
                      onTapOutside: (_) => _countFocus.unfocus(),
                    ),
                  ),
                  IconButton(
                    tooltip: 'One more',
                    icon: const Icon(Icons.add),
                    onPressed: count < ladder.length ? () => _setCount(count + 1, ladder.length) : null,
                  ),
                ],
              ),
              Align(
                alignment: Alignment.centerRight,
                child: Text(
                  '$count of ${ladder.length}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: tokens.textSecondary,
                    fontFeatures: AppTypography.numericFeatures,
                  ),
                ),
              ),
              if (ladder.length > 1)
                Slider(
                  value: count.toDouble(),
                  min: 1,
                  max: ladder.length.toDouble(),
                  divisions: ladder.length - 1,
                  label: '$count',
                  onChanged: (v) => _setCount(v.round(), ladder.length),
                ),
              if (ladder.length > 1)
                Wrap(
                  spacing: 8,
                  children: [
                    for (final e in _presets(ladder.length))
                      ChoiceChip(
                        label: Text(e.$1),
                        selected: count == e.$2,
                        onSelected: (_) => _setCount(e.$2, ladder.length),
                      ),
                  ],
                ),
              const Divider(),
              for (final p in picked) _LegRow(position: p, currency: widget.currency, inScope: widget.canCommand(p)),
              if (picked.isNotEmpty) ...[
                const Divider(),
                Text(
                  'Closes ${pickedLots.toStringAsFixed(2)} lots · est. net '
                  '${pickedNet > 0 ? '+' : ''}${formatMoney(pickedNet, widget.currency)}',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: tokens.pnl(pickedNet),
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Estimate from the last update; the close fills at the next market price.',
                  style: theme.textTheme.bodySmall?.copyWith(color: tokens.textSecondary),
                ),
              ],
              if (blockedReason != null) ...[
                const SizedBox(height: 8),
                Text(blockedReason, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error)),
              ],
              const SizedBox(height: 12),
              FilledButton(
                onPressed: canSubmit ? () => _confirm(context, side!, picked, pickedLots, pickedNet) : null,
                child: Text('Close ${picked.length} position${picked.length == 1 ? '' : 's'}'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _confirm(
    BuildContext context,
    OrderSide side,
    List<BasketPosition> picked,
    double lots,
    double net,
  ) async {
    // Snapshot the tickets BEFORE the dialog: the live preview can re-rank
    // underneath it, and what gets sent must be what the trader read.
    final tickets = [for (final p in picked) p.ticket];
    final endLabel = _end == RankEnd.top ? 'Top' : 'Bottom';
    final sideLabel = side == OrderSide.buy ? 'BUY' : 'SELL';
    final lines = [
      for (final p in picked)
        '#${p.ticket}  ${formatQuoteDistance(p.openPrice!)}  ${(p.volume ?? 0).toStringAsFixed(2)} lots',
    ].join('\n');
    final confirmed = await confirmDestructiveAction(
      context,
      title: 'Close $endLabel ${tickets.length}',
      body:
          'Fully closes these ${widget.symbol} $sideLabel position(s) at market:\n\n$lines\n\n'
          'Est. net ${net > 0 ? '+' : ''}${formatMoney(net, widget.currency)} on ${lots.toStringAsFixed(2)} lots.',
    );
    if (!confirmed || !mounted) return;
    widget.onClose(tickets, 'CLOSE_${_end == RankEnd.top ? 'TOP' : 'BOTTOM'}_${tickets.length}');
  }
}

class _LegRow extends StatelessWidget {
  const _LegRow({required this.position, required this.currency, required this.inScope});

  final BasketPosition position;
  final String? currency;
  final bool inScope;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final net = position.floatingPnl + position.swap + position.commission;
    final numeric = theme.textTheme.bodySmall?.copyWith(fontFeatures: AppTypography.numericFeatures);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '${formatQuoteDistance(position.openPrice!)}  ·  ${(position.volume ?? 0).toStringAsFixed(2)} lots',
              style: numeric?.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
          if (!inScope)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Icon(Icons.block, size: 14, color: theme.colorScheme.error),
            ),
          Text('#${position.ticket}', style: numeric?.copyWith(color: tokens.textSecondary)),
          const SizedBox(width: 10),
          Text(
            '${net > 0 ? '+' : ''}${formatMoney(net, currency)}',
            style: numeric?.copyWith(color: tokens.pnl(net), fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }
}
