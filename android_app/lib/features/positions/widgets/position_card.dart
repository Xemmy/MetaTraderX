import 'package:flutter/material.dart';

import '../../../core/models/basket_status.dart';
import '../../../core/models/symbol_info.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/format_money.dart';
import '../../../core/utils/price_format.dart';
import 'position_group_card.dart' show PnlBadge;

/// Compact single-position card: a `Symbol · Lots` title with a P/L badge,
/// chart and info affordances, a 3-column Avg Entry / SL / TP row (each stop
/// priced in account currency), and a 2x2 quick-action grid (Close at
/// Profit, Lock SL @ BE, Advanced, New Tranche).
///
/// Presentational only -- every action is an optional callback the caller
/// wires to whatever already handles it elsewhere (the symbol-scoped
/// breakeven sheets, the existing Modify SL/TP sheet, Scale In). A null
/// callback renders its button disabled with [disabledReason] as its
/// tooltip, rather than hiding it -- same convention
/// `UnmanagedPositionCard`'s "Rescue N/A" already uses, so a position this
/// build can't act on right now still shows what WOULD be available.
class PositionCard extends StatelessWidget {
  const PositionCard({
    super.key,
    required this.position,
    required this.pnl,
    this.symbolInfo,
    this.currency,
    this.infoChips = const [],
    this.onOpenChart,
    this.onCloseAtProfit,
    this.closeAtProfitDisabledReason,
    this.onLockSlBe,
    this.lockSlBeDisabledReason,
    this.onAdvanced,
    this.advancedDisabledReason,
    this.onNewTranche,
    this.newTrancheDisabledReason,
  });

  final BasketPosition position;

  /// The P/L figure to badge -- callers pass this rather than the card
  /// deriving it, since managed and unmanaged cards use slightly different
  /// conventions (floating-only vs. floating + swap + commission).
  final double pnl;

  /// Tick meta for this position's symbol, needed to turn its SL/TP price
  /// into a money distance. Null omits the $ figures under SL/TP -- same
  /// "waiting for price data" convention `PairAveragesSection` uses.
  final SymbolInfo? symbolInfo;
  final String? currency;

  /// Secondary facts (ticket, current price, swap, commission, ...) shown in
  /// the info bottom sheet rather than always on the card face.
  final List<Widget> infoChips;
  final VoidCallback? onOpenChart;

  final VoidCallback? onCloseAtProfit;
  final String? closeAtProfitDisabledReason;
  final VoidCallback? onLockSlBe;
  final String? lockSlBeDisabledReason;
  final VoidCallback? onAdvanced;
  final String? advancedDisabledReason;
  final VoidCallback? onNewTranche;
  final String? newTrancheDisabledReason;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final pnlColor = tokens.pnl(pnl);
    final lots = position.volume;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                [
                  position.symbol,
                  if (lots != null) '${lots.toStringAsFixed(2)} Lots',
                ].join(' · '),
                style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 6),
            PnlBadge(value: pnl, color: pnlColor),
            if (onOpenChart != null)
              IconButton(
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                icon: const Icon(Icons.show_chart),
                tooltip: 'Chart',
                onPressed: onOpenChart,
              ),
            IconButton(
              visualDensity: VisualDensity.compact,
              iconSize: 18,
              icon: const Icon(Icons.info_outline),
              tooltip: 'Details',
              onPressed: () => _showInfoSheet(context),
            ),
          ],
        ),
        const SizedBox(height: 6),
        _StatRow(
          currency: currency,
          entry: position.openPrice,
          sl: position.sl,
          tp: position.tp,
          volume: position.volume,
          tickValue: symbolInfo?.tickValue,
          tickSize: symbolInfo?.tickSize,
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: _ActionButton(
                icon: Icons.shield_outlined,
                label: 'Close at Profit',
                onPressed: onCloseAtProfit,
                disabledReason: closeAtProfitDisabledReason,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _ActionButton(
                icon: Icons.balance,
                label: 'Lock SL @ BE',
                onPressed: onLockSlBe,
                disabledReason: lockSlBeDisabledReason,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: _ActionButton(
                icon: Icons.tune,
                label: 'Advanced',
                onPressed: onAdvanced,
                disabledReason: advancedDisabledReason,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _ActionButton(
                icon: Icons.add_circle_outline,
                label: 'New Tranche',
                onPressed: onNewTranche,
                disabledReason: newTrancheDisabledReason,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _showInfoSheet(BuildContext context) {
    final theme = Theme.of(context);
    return showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${position.symbol} · #${position.ticket}', style: theme.textTheme.titleSmall),
            const SizedBox(height: 10),
            if (infoChips.isEmpty)
              Text('No further details reported.', style: theme.textTheme.bodySmall)
            else
              Wrap(spacing: 6, runSpacing: 6, children: infoChips),
          ],
        ),
      ),
    );
  }
}

/// Avg Entry / SL / TP, each with the $ distance that stop is worth -- the
/// per-LEG analogue of `PairAveragesSection._SideRow`'s aggregate stat grid,
/// using this one position's own entry/volume rather than a side-wide sum.
class _StatRow extends StatelessWidget {
  const _StatRow({
    required this.currency,
    required this.entry,
    required this.sl,
    required this.tp,
    required this.volume,
    required this.tickValue,
    required this.tickSize,
  });

  final String? currency;
  final double? entry;
  final double? sl;
  final double? tp;
  final double? volume;
  final double? tickValue;
  final double? tickSize;

  /// `(entry - stop).abs() / tickSize * tickValue * volume` -- same formula
  /// `averagesBySymbolAndSide`'s `riskToSlUsd`/`profitToTpUsd` use, applied
  /// to one leg instead of a side-wide sum.
  double? _usd(double? stop) {
    final e = entry;
    final v = volume;
    final tv = tickValue;
    final ts = tickSize;
    if (e == null || stop == null || v == null || v <= 0 || tv == null || ts == null || ts == 0) {
      return null;
    }
    return (e - stop).abs() / ts * tv * v;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final slUsd = _usd(sl);
    final tpUsd = _usd(tp);

    return DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: tokens.border, width: 1),
      ),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: _StatColumn(
                label: 'Avg Entry',
                value: entry == null ? null : formatQuoteDistance(entry!),
              ),
            ),
            VerticalDivider(width: 1, thickness: 1, color: tokens.border),
            Expanded(
              child: _StatColumn(
                label: 'SL (L)',
                value: sl == null ? null : formatQuoteDistance(sl!),
                sub: slUsd == null ? null : '-${formatMoney(slUsd, currency)}',
                subColor: tokens.negative,
              ),
            ),
            VerticalDivider(width: 1, thickness: 1, color: tokens.border),
            Expanded(
              child: _StatColumn(
                label: 'TP (R)',
                value: tp == null ? null : formatQuoteDistance(tp!),
                sub: tpUsd == null ? null : '+${formatMoney(tpUsd, currency)}',
                subColor: tokens.positive,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatColumn extends StatelessWidget {
  const _StatColumn({required this.label, this.value, this.sub, this.subColor});

  final String label;
  final String? value;
  final String? sub;
  final Color? subColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
          Text(
            value ?? '-- not set --',
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w600,
              color: value == null ? theme.colorScheme.outline : null,
            ),
          ),
          if (sub != null)
            Text(
              sub!,
              style: theme.textTheme.bodySmall?.copyWith(color: subColor, fontWeight: FontWeight.w600),
            ),
        ],
      ),
    );
  }
}

class _ActionButton extends StatelessWidget {
  const _ActionButton({required this.icon, required this.label, this.onPressed, this.disabledReason});

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final String? disabledReason;

  @override
  Widget build(BuildContext context) {
    final button = OutlinedButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 16),
      label: Text(label, overflow: TextOverflow.ellipsis),
    );
    if (onPressed != null || disabledReason == null) return button;
    return Tooltip(message: disabledReason!, child: button);
  }
}
