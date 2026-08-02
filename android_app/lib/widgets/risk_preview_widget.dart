import 'package:flutter/material.dart';

/// Cumulative Exposure & Risk Engine: renders the `[ Existing + New = Total ]`
/// breakdown for both lot exposure and dollar risk, combining vps_bridge's
/// live SYMBOL_EXPOSURE snapshot for a symbol ([openLots]/[pendingLots]/
/// [activeRiskUsd]) with whatever a trader currently has entered but hasn't
/// submitted yet ([newLots]/[newRiskUsd]).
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
  });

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

  double get _existingLots => openLots + pendingLots;
  double get _totalLots => _existingLots + newLots;
  double get _totalRiskUsd => activeRiskUsd + newRiskUsd;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final warningColor = Colors.orange.shade800;
    final riskColor = theme.colorScheme.error;

    return Card(
      margin: EdgeInsets.zero,
      color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            _PreviewRow(
              icon: Icons.warning_amber_rounded,
              iconColor: warningColor,
              label: 'Exposure',
              child: Text.rich(
                TextSpan(
                  style: theme.textTheme.bodyMedium,
                  children: [
                    TextSpan(text: '${_existingLots.toStringAsFixed(lotDecimals)} (Open) + '),
                    TextSpan(
                      text: '${newLots.toStringAsFixed(lotDecimals)} (New)',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const TextSpan(text: ' = '),
                    TextSpan(
                      text: '${_totalLots.toStringAsFixed(lotDecimals)} Lots Total',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 4),
            _PreviewRow(
              icon: Icons.shield_outlined,
              iconColor: riskColor,
              label: 'Projected Risk',
              child: Text.rich(
                TextSpan(
                  style: theme.textTheme.bodyMedium,
                  children: [
                    TextSpan(text: '\$${activeRiskUsd.toStringAsFixed(2)} (Active) + '),
                    TextSpan(
                      text: '\$${newRiskUsd.toStringAsFixed(2)} (New)',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    const TextSpan(text: ' = '),
                    TextSpan(
                      text: '\$${_totalRiskUsd.toStringAsFixed(2)}',
                      style: TextStyle(fontWeight: FontWeight.bold, color: riskColor),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PreviewRow extends StatelessWidget {
  const _PreviewRow({required this.icon, required this.iconColor, required this.label, required this.child});

  final IconData icon;
  final Color iconColor;
  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 16, color: iconColor),
        const SizedBox(width: 6),
        Expanded(child: child),
      ],
    );
  }
}
