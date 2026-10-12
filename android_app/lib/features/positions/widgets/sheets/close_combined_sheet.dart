import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/models/basket_status.dart';
import '../../../../core/models/execute_order.dart';
import '../../../../core/network/connection_status.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/theme/theme_context.dart';
import '../../../../core/utils/format_money.dart';
import '../../../../core/utils/position_average_calculator.dart';
import '../../../../core/utils/price_format.dart';
import '../../../../core/utils/rank_legs.dart';
import '../../../../widgets/confirm_destructive_action.dart';
import '../../../dashboard/providers/dashboard_providers.dart';

/// Opens [CloseCombinedSheet] for the combined (matching sides only) panel,
/// bound to the LIVE basket so the preview tracks BASKET_STATUS. [symbol]
/// null means every pair the combined panel shows; otherwise just that pair.
///
/// The leg set is recomputed with the same
/// [positionsWithBothManagedAndHandOpened] the panel itself renders from, so
/// the sheet can never offer to close a leg the panel did not count.
Future<void> showCloseCombinedSheet(BuildContext context, {String? symbol}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (sheetContext) => Consumer(
      builder: (_, ref, __) {
        final state = ref.watch(dashboardProvider);
        final status = state.basketStatus;
        final positions = status?.positions ?? const <BasketPosition>[];
        final overlap = positionsWithBothManagedAndHandOpened(
          positions.where((p) => p.isManaged),
          positions.where((p) => !p.isManaged),
        );
        return CloseCombinedSheet(
          symbol: symbol,
          legs: symbol == null ? overlap : overlap.where((p) => p.symbol == symbol).toList(),
          currency: state.currency,
          enabled: state.connectionStatus == WebSocketConnectionStatus.connected,
          canCommand: (p) => status?.canCommand(p) ?? false,
          onClose: (tickets, reason) {
            // One CLOSE_POSITIONS frame carries at most 50 tickets; a wider
            // "close all" goes out as consecutive frames of the SAME
            // previewed set, never re-derived.
            final notifier = ref.read(dashboardProvider.notifier);
            for (final batch in chunkTickets(tickets)) {
              notifier.closePositions(batch, reason: reason);
            }
            Navigator.of(sheetContext).pop();
          },
        );
      },
    ),
  );
}

/// Close every leg of the combined panel -- EA-managed AND hand-opened --
/// for one pair ([symbol]) or for all of them ([symbol] null), optionally
/// narrowed to one side.
///
/// Safety stance, same as [CloseByRankSheet]:
///  * The exact tickets shown are what gets sent (CLOSE_POSITIONS); the EA
///    never widens or re-derives the set.
///  * A picked leg outside the Basket Command Scope BLOCKS the action rather
///    than being silently dropped -- otherwise "Close all" would leave the
///    hand-opened half of a blended side open without saying so.
class CloseCombinedSheet extends StatefulWidget {
  const CloseCombinedSheet({
    super.key,
    required this.symbol,
    required this.legs,
    required this.currency,
    required this.enabled,
    required this.canCommand,
    required this.onClose,
  });

  /// Null = every pair in the combined panel.
  final String? symbol;

  /// The combined panel's legs in scope of this sheet, both sides.
  final List<BasketPosition> legs;
  final String? currency;
  final bool enabled;

  /// [BasketStatus.canCommand] -- whether the EA will accept a close for it.
  final bool Function(BasketPosition) canCommand;

  /// Receives the confirmed tickets (possibly more than one frame's worth)
  /// and a short log label.
  final void Function(List<int> tickets, String reason) onClose;

  @override
  State<CloseCombinedSheet> createState() => _CloseCombinedSheetState();
}

class _CloseCombinedSheetState extends State<CloseCombinedSheet> {
  /// Null = both sides.
  OrderSide? _side;

  List<OrderSide> get _sidesPresent => [
    for (final s in OrderSide.values)
      if (widget.legs.any((p) => p.direction == s)) s,
  ];

  List<BasketPosition> _picked() {
    final side = _side != null && _sidesPresent.contains(_side) ? _side : null;
    final picked = side == null ? [...widget.legs] : widget.legs.where((p) => p.direction == side).toList();
    // Stable, readable order: symbol, then BUY before SELL, then EA before
    // hand-opened, then ticket.
    picked.sort((a, b) {
      final bySymbol = a.symbol.compareTo(b.symbol);
      if (bySymbol != 0) return bySymbol;
      final bySide = (a.direction?.index ?? 9).compareTo(b.direction?.index ?? 9);
      if (bySide != 0) return bySide;
      if (a.isManaged != b.isManaged) return a.isManaged ? -1 : 1;
      return a.ticket.compareTo(b.ticket);
    });
    return picked;
  }

  String get _scopeLabel => widget.symbol ?? 'all combined pairs';

  String _reason() {
    final side = _side != null && _sidesPresent.contains(_side) ? '_${_side == OrderSide.buy ? 'BUY' : 'SELL'}' : '';
    final raw = 'CLOSE_COMBINED_${widget.symbol ?? 'ALL'}$side';
    // Schema caps the log label at 64 characters.
    return raw.length > 64 ? raw.substring(0, 64) : raw;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final picked = _picked();
    final outOfScope = picked.where((p) => !widget.canCommand(p)).length;
    final lots = picked.fold<double>(0, (sum, p) => sum + (p.volume ?? 0));
    final net = netPnlOf(picked);

    String? blockedReason;
    if (picked.isEmpty) {
      blockedReason = 'No open positions in the combined panel${widget.symbol == null ? '' : ' for ${widget.symbol}'}.';
    } else if (outOfScope > 0) {
      blockedReason =
          '$outOfScope of these position(s) are outside the Basket Command Scope — '
          'widen it in Settings > EA Tuning > Basket Command Scope.';
    }
    final canSubmit = widget.enabled && blockedReason == null;

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.of(context).viewInsets.bottom),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Close combined — $_scopeLabel', style: theme.textTheme.titleMedium),
              const SizedBox(height: 4),
              Text(
                'Fully closes every position the combined panel counts here — both the EA\'s grid legs and '
                'your hand-opened trades on the matching side.',
                style: theme.textTheme.bodySmall?.copyWith(color: tokens.textSecondary),
              ),
              const SizedBox(height: 12),
              if (_sidesPresent.length > 1) ...[
                SegmentedButton<OrderSide?>(
                  segments: const [
                    ButtonSegment(value: null, label: Text('Both')),
                    ButtonSegment(value: OrderSide.buy, label: Text('Buys')),
                    ButtonSegment(value: OrderSide.sell, label: Text('Sells')),
                  ],
                  selected: {_side},
                  onSelectionChanged: (s) => setState(() => _side = s.first),
                ),
                const SizedBox(height: 8),
              ],
              const Divider(),
              for (final p in picked)
                _LegRow(
                  position: p,
                  currency: widget.currency,
                  inScope: widget.canCommand(p),
                  showSymbol: widget.symbol == null,
                ),
              if (picked.isNotEmpty) ...[
                const Divider(),
                Text(
                  'Closes ${picked.length} position${picked.length == 1 ? '' : 's'} · '
                  '${lots.toStringAsFixed(2)} lots · est. net '
                  '${net > 0 ? '+' : ''}${formatMoney(net, widget.currency)}',
                  style: theme.textTheme.bodyMedium?.copyWith(color: tokens.pnl(net), fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 2),
                Text(
                  'Estimate from the last update; closes fill at the next market price. '
                  'A position held by a live Rescue Hedge is skipped by the EA.',
                  style: theme.textTheme.bodySmall?.copyWith(color: tokens.textSecondary),
                ),
              ],
              if (blockedReason != null) ...[
                const SizedBox(height: 8),
                Text(blockedReason, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error)),
              ],
              const SizedBox(height: 12),
              FilledButton(
                onPressed: canSubmit ? () => _confirm(context, picked, lots, net) : null,
                child: Text('Close ${picked.length} position${picked.length == 1 ? '' : 's'}'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _confirm(BuildContext context, List<BasketPosition> picked, double lots, double net) async {
    // Snapshot BEFORE the dialog: the live preview can change underneath it,
    // and what gets sent must be what the trader read.
    final tickets = [for (final p in picked) p.ticket];
    final reason = _reason();

    // One line per (symbol, side) rather than per ticket -- "all" can be
    // dozens of legs, and the sheet behind the dialog already lists them.
    final summary = <String, ({int ea, int manual, double lots})>{};
    for (final p in picked) {
      final key = '${p.symbol} ${p.direction == OrderSide.sell ? 'SELL' : 'BUY'}';
      final prev = summary[key] ?? (ea: 0, manual: 0, lots: 0.0);
      summary[key] = (
        ea: prev.ea + (p.isManaged ? 1 : 0),
        manual: prev.manual + (p.isManaged ? 0 : 1),
        lots: prev.lots + (p.volume ?? 0),
      );
    }
    final lines = [
      for (final e in summary.entries)
        '${e.key}  ${e.value.lots.toStringAsFixed(2)} lots  (${e.value.ea} EA, ${e.value.manual} hand-opened)',
    ].join('\n');

    final confirmed = await confirmDestructiveAction(
      context,
      title: 'Close ${tickets.length} position${tickets.length == 1 ? '' : 's'}',
      body:
          'Fully closes these combined positions at market:\n\n$lines\n\n'
          'Est. net ${net > 0 ? '+' : ''}${formatMoney(net, widget.currency)} on ${lots.toStringAsFixed(2)} lots.',
    );
    if (!confirmed || !mounted) return;
    widget.onClose(tickets, reason);
  }
}

class _LegRow extends StatelessWidget {
  const _LegRow({required this.position, required this.currency, required this.inScope, required this.showSymbol});

  final BasketPosition position;
  final String? currency;
  final bool inScope;
  final bool showSymbol;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final net = position.floatingPnl + position.swap + position.commission;
    final numeric = theme.textTheme.bodySmall?.copyWith(fontFeatures: AppTypography.numericFeatures);
    final isBuy = position.direction != OrderSide.sell;
    final entry = position.openPrice == null ? '—' : formatQuoteDistance(position.openPrice!);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          SizedBox(
            width: 30,
            child: Text(
              isBuy ? 'BUY' : 'SELL',
              style: theme.textTheme.labelSmall?.copyWith(
                color: isBuy ? tokens.positive : tokens.negative,
                fontWeight: FontWeight.w800,
                fontSize: 10,
              ),
            ),
          ),
          Expanded(
            child: Text(
              '${showSymbol ? '${position.symbol}  ' : ''}$entry  ·  '
              '${(position.volume ?? 0).toStringAsFixed(2)} lots  ·  ${position.isManaged ? 'EA' : 'hand'}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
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
