import 'package:flutter/material.dart';

import '../../../core/models/basket_status.dart';
import '../../../core/models/execute_order.dart';
import '../../../core/models/symbol_info.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/format_money.dart';
import '../../../core/utils/price_format.dart';
import '../../../widgets/live_flash.dart';
import '../../../widgets/price_track.dart';

/// Slim single-position card, built to stay short however large the numbers
/// get:
///
///  1. `Symbol · Lots` title, a P/L pill, chart and info icons.
///  2. One muted meta line: side, tranche, ticket, swap, commission.
///  3. A 4-cell Entry / Now / SL / TP strip, with the money each stop is
///     worth under SL and TP. Every value scales down to fit its cell rather
///     than wrapping, so a 6-digit index price or a 5-figure P/L never
///     pushes the card taller.
///  4. One row of compact actions: Close at Profit, Lock SL @ BE, Advanced,
///     New Tranche.
///
/// Presentational only -- every action is an optional callback the caller
/// wires to whatever already handles it (the symbol-scoped breakeven sheets,
/// the Modify SL/TP sheet, Scale In). A null callback renders its action
/// disabled with its reason as the tooltip rather than hiding it -- the same
/// convention `UnmanagedPositionCard`'s "Rescue N/A" uses, so a position that
/// can't be acted on right now still shows what would be available.
class PositionCard extends StatelessWidget {
  const PositionCard({
    super.key,
    required this.position,
    required this.pnl,
    this.symbolInfo,
    this.currency,
    this.metaPrefix,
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
    this.onClose,
  });

  final BasketPosition position;

  /// The P/L figure to show -- callers pass it rather than the card deriving
  /// it, since managed and unmanaged cards use different conventions
  /// (floating-only vs. floating + swap + commission).
  final double pnl;

  /// Tick meta for this position's symbol, needed to turn SL/TP into money.
  /// Null omits the money figures rather than guessing them.
  final SymbolInfo? symbolInfo;
  final String? currency;

  /// Optional leading label for the meta line (a tranche name such as
  /// "Grid-L2"), shown before the ticket.
  final String? metaPrefix;

  /// Extra facts for the info sheet.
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

  /// Closes this one position. Callers route it through the same
  /// confirmDestructiveAction their swipe-to-close uses: the swipe was the
  /// only way to close a single managed leg, which switch access and many
  /// screen-reader users cannot perform. Null hides the button.
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final lots = position.volume;
    final muted = theme.textTheme.bodySmall?.copyWith(color: tokens.textSecondary, fontSize: 11);
    final direction = position.direction;

    final meta = [
      if (direction != null) direction == OrderSide.buy ? 'BUY' : 'SELL',
      if (metaPrefix != null && metaPrefix!.isNotEmpty) metaPrefix!,
      '#${position.ticket}',
      'swap ${position.swap.toStringAsFixed(2)}',
      'comm ${position.commission.toStringAsFixed(2)}',
    ].join(' · ');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                [position.symbol, if (lots != null) '${lots.toStringAsFixed(2)} Lots'].join(' · '),
                style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            const SizedBox(width: 6),
            _PnlPill(value: pnl, currency: currency, identity: position.ticket),
            if (onOpenChart != null) _TinyIcon(icon: Icons.show_chart, tooltip: 'Chart', onPressed: onOpenChart),
            _TinyIcon(icon: Icons.info_outline, tooltip: 'Details', onPressed: () => _showInfoSheet(context)),
            if (onClose != null)
              _TinyIcon(
                key: ValueKey('position-close-${position.ticket}'),
                icon: Icons.close,
                tooltip: 'Close position',
                onPressed: onClose,
                color: context.tokens.negative,
              ),
          ],
        ),
        Text(meta, style: muted),
        const SizedBox(height: 6),
        _StatStrip(
          digits: symbolInfo?.digits,
          currency: currency,
          entry: position.openPrice,
          current: position.currentPrice,
          sl: position.sl,
          tp: position.tp,
          slVirtual: position.slVirtual,
          tpVirtual: position.tpVirtual,
          volume: position.volume,
          tickValue: symbolInfo?.tickValue,
          tickSize: symbolInfo?.tickSize,
        ),
        PositionPriceTrack(
          entry: position.openPrice,
          now: position.currentPrice,
          sl: position.sl,
          tp: position.tp,
          pnl: pnl,
          digits: symbolInfo?.digits ?? 5,
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            _MiniAction(
              icon: Icons.shield_outlined,
              label: 'Close at Profit',
              onPressed: onCloseAtProfit,
              disabledReason: closeAtProfitDisabledReason,
            ),
            const SizedBox(width: 4),
            _MiniAction(
              icon: Icons.balance,
              label: 'Lock SL @ BE',
              onPressed: onLockSlBe,
              disabledReason: lockSlBeDisabledReason,
            ),
            const SizedBox(width: 4),
            _MiniAction(
              icon: Icons.tune,
              label: 'Advanced',
              onPressed: onAdvanced,
              disabledReason: advancedDisabledReason,
            ),
            const SizedBox(width: 4),
            _MiniAction(
              icon: Icons.add_circle_outline,
              label: 'New Tranche',
              onPressed: onNewTranche,
              disabledReason: newTrancheDisabledReason,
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
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${position.symbol} · ticket ${position.ticket}', style: theme.textTheme.titleSmall),
              const SizedBox(height: 10),
              if (infoChips.isEmpty)
                Text('No further details reported.', style: theme.textTheme.bodySmall)
              else
                Wrap(spacing: 6, runSpacing: 6, children: infoChips),
            ],
          ),
        ),
      ),
    );
  }
}

/// Signed P/L in account currency, shrinking to fit rather than growing the
/// row when the figure is large.
class _PnlPill extends StatelessWidget {
  const _PnlPill({required this.value, this.currency, this.identity});

  final double value;
  final String? currency;

  /// The position this pill belongs to, so a reused row never flashes a
  /// different position's figure as if it had moved.
  final Object? identity;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final color = tokens.pnl(value);
    return LiveFlash(
      value: value,
      identity: identity,
      borderRadius: BorderRadius.circular(20),
      bleed: const EdgeInsets.all(2),
      child: _pill(tokens, color),
    );
  }

  Widget _pill(AppTokens tokens, Color color) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 120),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: tokens.fillOf(color),
          border: Border.all(color: tokens.strokeOf(color)),
          borderRadius: BorderRadius.circular(20),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            formatSignedMoney(value, currency),
            maxLines: 1,
            style: TextStyle(
              color: color,
              fontWeight: FontWeight.w700,
              fontSize: 12,
              fontFeatures: AppTypography.numericFeatures,
            ),
          ),
        ),
      ),
    );
  }
}

class _TinyIcon extends StatelessWidget {
  const _TinyIcon({super.key, required this.icon, required this.tooltip, required this.onPressed, this.color});

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      icon: Icon(icon),
      iconSize: 17,
      tooltip: tooltip,
      padding: EdgeInsets.zero,
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
      color: color ?? context.tokens.textSecondary,
      onPressed: onPressed,
    );
  }
}

/// Entry / Now / SL / TP. SL and TP carry the money that stop is worth for
/// this one leg: `|entry - stop| / tickSize * tickValue * volume`, the same
/// formula `averagesBySymbolAndSide` sums per side.
class _StatStrip extends StatelessWidget {
  const _StatStrip({
    required this.digits,
    required this.currency,
    required this.entry,
    required this.current,
    required this.sl,
    required this.tp,
    this.slVirtual = false,
    this.tpVirtual = false,
    required this.volume,
    required this.tickValue,
    required this.tickSize,
  });

  /// The symbol's real SYMBOL_DIGITS when SYMBOL_INFO has streamed. Before
  /// then, the same fallback TranchePositionRow uses: 5 decimals for an
  /// FX/metal-scale quote, 2 for anything priced 50 or above.
  final int? digits;
  final String? currency;
  final double? entry;
  final double? current;
  final double? sl;
  final double? tp;

  /// The level is the EA's own virtual one (mt5_ea/VirtualSlTp.mqh): not on
  /// the MT5 chart, enforced by the EA while it runs. Said in the label so the
  /// trader can tell it from a broker-side stop at a glance.
  final bool slVirtual;
  final bool tpVirtual;
  final double? volume;
  final double? tickValue;
  final double? tickSize;

  double? _usd(double? stop) {
    final e = entry;
    final v = volume;
    final tv = tickValue;
    final ts = tickSize;
    if (e == null || stop == null || v == null || v <= 0 || tv == null || ts == null || ts <= 0) return null;
    return (e - stop).abs() / ts * tv * v;
  }

  String _price(double value) {
    final reference = entry ?? current ?? value;
    return value.toStringAsFixed(digits ?? guessPriceDigits(reference));
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final slUsd = _usd(sl);
    final tpUsd = _usd(tp);
    Widget divider() => VerticalDivider(width: 1, thickness: 1, color: tokens.border);

    return Container(
      decoration: BoxDecoration(
        color: tokens.surface,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: tokens.border),
      ),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Cell(label: 'Entry', value: entry == null ? null : _price(entry!)),
            divider(),
            _Cell(label: 'Now', value: current == null ? null : _price(current!)),
            divider(),
            _Cell(
              label: slVirtual ? 'SL · virtual' : 'SL',
              value: sl == null ? null : _price(sl!),
              sub: slUsd == null ? null : '-${formatMoney(slUsd, currency)}',
              subColor: tokens.negative,
            ),
            divider(),
            _Cell(
              label: tpVirtual ? 'TP · virtual' : 'TP',
              value: tp == null ? null : _price(tp!),
              sub: tpUsd == null ? null : '+${formatMoney(tpUsd, currency)}',
              subColor: tokens.positive,
            ),
          ],
        ),
      ),
    );
  }
}

class _Cell extends StatelessWidget {
  const _Cell({required this.label, this.value, this.sub, this.subColor});

  final String label;
  final String? value;
  final String? sub;
  final Color? subColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label, style: theme.textTheme.labelSmall?.copyWith(color: tokens.textSecondary, fontSize: 10)),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                value ?? '—',
                maxLines: 1,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: value == null ? tokens.textSecondary : null,
                  fontFeatures: AppTypography.numericFeatures,
                ),
              ),
            ),
            if (sub != null)
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  sub!,
                  maxLines: 1,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: subColor,
                    fontWeight: FontWeight.w600,
                    fontSize: 10,
                    fontFeatures: AppTypography.numericFeatures,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// One compact action: icon over a one-line label, a quarter of the row.
class _MiniAction extends StatelessWidget {
  const _MiniAction({required this.icon, required this.label, this.onPressed, this.disabledReason});

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final String? disabledReason;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final enabled = onPressed != null;
    final color = enabled ? tokens.brand : tokens.textSecondary.withValues(alpha: 0.5);
    return Expanded(
      child: Tooltip(
        message: enabled ? label : (disabledReason ?? label),
        child: Semantics(
          button: true,
          enabled: enabled,
          label: label,
          child: InkWell(
            onTap: onPressed,
            borderRadius: BorderRadius.circular(8),
            child: Container(
              height: 34,
              padding: const EdgeInsets.symmetric(horizontal: 4),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: enabled ? tokens.strokeOf(tokens.brand) : tokens.border),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, size: 14, color: color),
                  const SizedBox(width: 3),
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        label,
                        maxLines: 1,
                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: color),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
