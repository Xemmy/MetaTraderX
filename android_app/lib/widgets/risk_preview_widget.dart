import 'package:flutter/material.dart';

import '../core/utils/format_money.dart';

/// Cumulative Exposure & Risk Engine: renders a single-line
/// `Exposure: [Open] + [New] = [Total] Lots | Max Risk: [money]` pill,
/// combining vps_bridge's live SYMBOL_EXPOSURE snapshot for a symbol
/// ([openLots]/[pendingLots]/[activeRiskUsd]) with whatever a trader
/// currently has entered but hasn't submitted yet ([newLots]/[newRiskUsd]).
///
/// Shared verbatim between the Command Bar Execution screen (above the
/// Buy/Sell buttons) and the Positions screen's Scale-In modal (above the
/// confirm button) -- the whole point is that both surfaces show the exact
/// same math for "what would this add to my total exposure on this symbol".
class CumulativeRiskPreview extends StatelessWidget {
  const CumulativeRiskPreview({
    super.key,
    required this.openLots,
    required this.pendingLots,
    required this.newLots,
    required this.activeRiskUsd,
    required this.newRiskUsd,
    this.lotDecimals = 2,
    this.isDanger = false,
    this.currency,
  });

  /// Account currency, threaded from each call site's own dashboard read --
  /// this widget lives in `lib/widgets/` and has no provider access. Null
  /// renders a bare number rather than assuming dollars.
  final String? currency;

  /// Backend.open_lots -- already-open volume on this symbol.
  final double openLots;

  /// Backend.pending_lots -- working/pending order volume on this symbol.
  final double pendingLots;

  /// UI.input_lots * Strategy.multiplier -- the new trade's projected
  /// contribution, already scaled by the caller.
  final double newLots;

  /// Backend.active_risk_usd -- dollar risk already committed on this symbol.
  final double activeRiskUsd;

  /// The new trade's own calculated dollar risk (SL distance * lot size *
  /// tick value), computed by the caller.
  final double newRiskUsd;

  final int lotDecimals;

  /// True when the trade this preview describes shouldn't be sent as-is
  /// (e.g. the stop loss is tighter than the broker's stop level, or the
  /// spread is dangerously wide) -- renders the pill in the theme's error
  /// color instead of neutral. Purely visual: the caller is responsible for
  /// actually disabling execution when this is true.
  final bool isDanger;

  double get _existingLots => openLots + pendingLots;
  double get _totalLots => _existingLots + newLots;
  double get _totalRiskUsd => activeRiskUsd + newRiskUsd;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final riskColor = theme.colorScheme.error;
    final background = isDanger
        ? riskColor.withValues(alpha: 0.12)
        : theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(10),
        border: isDanger ? Border.all(color: riskColor, width: 1.5) : null,
      ),
      child: Row(
        children: [
          Icon(
            isDanger ? Icons.warning_amber_rounded : Icons.shield_outlined,
            size: 16,
            color: isDanger ? riskColor : theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text.rich(
              TextSpan(
                style: theme.textTheme.bodySmall,
                children: [
                  const TextSpan(text: 'Exposure: '),
                  // "(Open)" alone would misdescribe the figure once resting
                  // orders actually contribute to it -- pendingLots was
                  // hardcoded 0 upstream until BASKET_STATUS began reporting
                  // working orders.
                  TextSpan(
                    text: '${_existingLots.toStringAsFixed(lotDecimals)} '
                        '${pendingLots > 0 ? '(Open+Pending)' : '(Open)'} + ',
                  ),
                  TextSpan(
                    text: '${newLots.toStringAsFixed(lotDecimals)} (New)',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  const TextSpan(text: ' = '),
                  TextSpan(
                    text: '${_totalLots.toStringAsFixed(lotDecimals)} Lots',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  const TextSpan(text: '  |  Max Risk: '),
                  TextSpan(
                    text: formatMoney(_totalRiskUsd, currency),
                    style: TextStyle(fontWeight: FontWeight.bold, color: isDanger ? riskColor : null),
                  ),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}
