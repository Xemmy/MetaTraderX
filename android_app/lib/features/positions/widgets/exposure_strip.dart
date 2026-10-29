import 'package:flutter/material.dart';

import '../../../core/models/basket_status.dart';
import '../../../core/models/execute_order.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/format_money.dart';

/// Buy/sell/net lots for one symbol, across EVERY open position on it --
/// EA-managed, hand-opened and rescue hedges alike. This is the "how much am
/// I actually carrying" answer, which the per-deploy cards and the split
/// managed/hand-opened averages panels each only show part of.
class SymbolExposure {
  SymbolExposure(this.symbol);

  final String symbol;
  double buyLots = 0;
  double sellLots = 0;
  int buyCount = 0;
  int sellCount = 0;

  /// Floating P/L plus swap and commission.
  double netPnl = 0;

  /// Positions that currently have a Rescue Hedge running on them.
  int hedgedCount = 0;

  /// Buy minus sell. Positive is net long.
  double get netLots => buyLots - sellLots;

  /// Under half a hundredth of a lot counts as flat, so float noise from
  /// summing many 0.01 legs never reads as a tiny directional position.
  bool get isFlat => netLots.abs() < 0.005;
}

/// Groups [positions] by symbol into [SymbolExposure]s, sorted by symbol.
///
/// A position whose side or volume is unknown (an EA older than those
/// BASKET_STATUS fields) still counts toward P/L, but not toward lots --
/// guessing a side would make the net figure wrong, which is worse than
/// leaving it out.
List<SymbolExposure> computeExposure(
  List<BasketPosition> positions, {
  bool Function(int ticket)? isHedged,
}) {
  final bySymbol = <String, SymbolExposure>{};
  for (final p in positions) {
    final e = bySymbol.putIfAbsent(p.symbol, () => SymbolExposure(p.symbol));
    e.netPnl += p.floatingPnl + p.swap + p.commission;
    if (isHedged != null && isHedged(p.ticket)) e.hedgedCount++;
    final volume = p.volume;
    if (volume == null) continue;
    if (p.direction == OrderSide.buy) {
      e.buyLots += volume;
      e.buyCount++;
    } else if (p.direction == OrderSide.sell) {
      e.sellLots += volume;
      e.sellCount++;
    }
  }
  final list = bySymbol.values.toList()
    ..sort((a, b) => a.symbol.compareTo(b.symbol));
  return list;
}

/// A slim card at the top of the Positions tab: one row per symbol with the
/// total BUY lots, total SELL lots, the net, and the net P/L -- plus a
/// "hedged" mark while a Rescue Hedge is running on any of its positions.
class ExposureStrip extends StatelessWidget {
  const ExposureStrip({
    super.key,
    required this.positions,
    this.currency,
    this.isHedged,
    this.onTapSymbol,
  });

  final List<BasketPosition> positions;
  final String? currency;
  final bool Function(int ticket)? isHedged;

  /// Tapping a row narrows the list below to that symbol.
  final void Function(String symbol)? onTapSymbol;

  @override
  Widget build(BuildContext context) {
    final exposures = computeExposure(positions, isHedged: isHedged);
    if (exposures.isEmpty) return const SizedBox.shrink();
    final tokens = context.tokens;

    final rows = <Widget>[
      for (final e in exposures)
        _ExposureRow(
          label: e.symbol,
          exposure: e,
          currency: currency,
          onTap: onTapSymbol == null ? null : () => onTapSymbol!(e.symbol),
        ),
    ];
    if (exposures.length > 1) {
      final total = SymbolExposure('Total');
      for (final e in exposures) {
        total
          ..buyLots += e.buyLots
          ..sellLots += e.sellLots
          ..buyCount += e.buyCount
          ..sellCount += e.sellCount
          ..netPnl += e.netPnl
          ..hedgedCount += e.hedgedCount;
      }
      rows.add(Divider(height: 1, color: tokens.border));
      // No net-lots figure for the total: 1 lot of gold and 1 lot of EURUSD
      // do not cancel, so a cross-symbol net would be meaningless.
      rows.add(_ExposureRow(
        label: 'Total',
        exposure: total,
        currency: currency,
        showNet: false,
      ));
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: tokens.surfaceRaised,
        border: Border.all(color: tokens.border),
        borderRadius: BorderRadius.circular(12),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: rows,
      ),
    );
  }
}

String _lots(double v) => v.toStringAsFixed(2);

class _ExposureRow extends StatelessWidget {
  const _ExposureRow({
    required this.label,
    required this.exposure,
    required this.currency,
    this.onTap,
    this.showNet = true,
  });

  final String label;
  final SymbolExposure exposure;
  final String? currency;
  final VoidCallback? onTap;
  final bool showNet;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final e = exposure;
    final small = theme.textTheme.labelSmall?.copyWith(
      color: tokens.textSecondary,
      fontSize: 10,
    );
    final value = theme.textTheme.bodyMedium?.copyWith(
      fontWeight: FontWeight.w700,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    final netSide = e.isFlat ? 'FLAT' : (e.netLots > 0 ? 'BUY' : 'SELL');
    final netColor = e.isFlat
        ? tokens.textSecondary
        : (e.netLots > 0 ? tokens.positive : tokens.negative);

    Widget cell(String caption, String text, Color? color, {int flex = 3}) =>
        Expanded(
          flex: flex,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(caption, style: small, maxLines: 1),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(text, style: value?.copyWith(color: color), maxLines: 1),
              ),
            ],
          ),
        );

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Expanded(
              flex: 4,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(label, style: value, maxLines: 1),
                  ),
                  if (e.hedgedCount > 0)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.shield_outlined, size: 11, color: tokens.brand),
                        const SizedBox(width: 2),
                        Flexible(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Text(
                              'hedged ${e.hedgedCount}',
                              style: small?.copyWith(color: tokens.brand),
                              maxLines: 1,
                            ),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
            cell('BUY (${e.buyCount})', _lots(e.buyLots), e.buyLots > 0 ? tokens.positive : tokens.textSecondary),
            cell('SELL (${e.sellCount})', _lots(e.sellLots), e.sellLots > 0 ? tokens.negative : tokens.textSecondary),
            if (showNet)
              cell('NET', e.isFlat ? 'FLAT' : '${_lots(e.netLots.abs())} $netSide', netColor, flex: 4)
            else
              const Spacer(flex: 4),
            cell(
              'P/L',
              formatSignedMoney(e.netPnl, currency),
              tokens.pnl(e.netPnl),
              flex: 4,
            ),
          ],
        ),
      ),
    );
  }
}
