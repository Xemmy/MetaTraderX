import 'package:flutter/material.dart';

import '../../../core/models/trade_zones_status.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/format_money.dart';
import '../../../widgets/status_pill.dart';

/// One zone on the Zones panel: side, symbol, state, the range, how close
/// price is, how many legs have filled, and the stop and take profit every
/// leg shares. Pause / Resume and Remove are callbacks, so the card never
/// talks to the socket itself.
class TradeZoneCard extends StatelessWidget {
  const TradeZoneCard({
    super.key,
    required this.zone,
    required this.currency,
    required this.onPause,
    required this.onResume,
    required this.onRemove,
  });

  final TradeZoneStatus zone;
  final String? currency;
  final VoidCallback onPause;
  final VoidCallback onResume;
  final VoidCallback onRemove;

  static String price(double v) {
    final text = v.toStringAsFixed(5).replaceFirst(RegExp(r'0+$'), '');
    return text.endsWith('.') ? text.substring(0, text.length - 1) : text;
  }

  Color _stateColor(BuildContext context) {
    final tokens = context.tokens;
    return switch (zone.state) {
      'ACTIVE' => tokens.positive,
      'APPROACHING' => tokens.brand,
      _ => tokens.textSecondary,
    };
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final text = context.text;
    final sideColor = zone.isBuy ? tokens.positive : tokens.negative;
    final busy = zone.state == 'REMOVING';
    final filled = zone.tranchesFilled;
    final planned = zone.tranchesPlanned;
    final range = '${price(zone.lowerPrice)} – ${price(zone.upperPrice)}';

    return Opacity(
      opacity: zone.isFinished ? 0.6 : 1,
      child: Container(
        key: ValueKey('zone-card-${zone.zoneId}'),
        padding: const EdgeInsets.all(AppSpacing.md),
        decoration: BoxDecoration(
          color: tokens.surface,
          border: Border.all(color: tokens.border),
          borderRadius: BorderRadius.circular(AppSpacing.md),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                StatusPill(label: zone.isBuy ? 'BUY' : 'SELL', accent: sideColor),
                const SizedBox(width: AppSpacing.sm),
                Expanded(child: Text(zone.symbol, style: text.titleSmall)),
                if (zone.alert) Padding(padding: const EdgeInsets.only(right: AppSpacing.sm), child: Icon(Icons.notifications_active_outlined, size: 16, color: tokens.textSecondary)),
                StatusPill(label: zone.stateLabel, accent: _stateColor(context)),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              zone.state == 'PENDING' || zone.state == 'APPROACHING' ? '$range · ${zone.distancePips.toStringAsFixed(1)} pips away' : range,
              style: text.bodyMedium,
            ),
            if (planned > 0) ...[
              const SizedBox(height: AppSpacing.sm),
              Row(
                children: [
                  for (var i = 0; i < planned; i++)
                    Expanded(
                      child: Container(
                        height: 6,
                        margin: EdgeInsets.only(right: i == planned - 1 ? 0 : 4),
                        decoration: BoxDecoration(color: i < filled ? tokens.positive : tokens.border, borderRadius: BorderRadius.circular(3)),
                      ),
                    ),
                ],
              ),
            ],
            const SizedBox(height: AppSpacing.xs),
            Text(
              [
                if (filled > 0) '$filled of $planned filled' else '$planned limit${planned == 1 ? '' : 's'}',
                if (zone.avgEntry != null) 'avg ${price(zone.avgEntry!)}',
                if (zone.openVolume > 0) formatMoney(zone.floatingPnl, currency),
              ].join(' · '),
              style: text.bodySmall?.copyWith(color: tokens.textSecondary),
            ),
            Text(
              'Risk ${zone.totalRiskPercent.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '')}% · SL ${price(zone.stopLoss)} · TP ${price(zone.takeProfit)}',
              style: text.bodySmall?.copyWith(color: tokens.textSecondary),
            ),
            if (zone.reentries > 0)
              Text(
                zone.reentriesUsed > 0 ? 'Reentry ${zone.reentriesUsed} of ${zone.reentries} · re-places the limits after each take profit' : 'Up to ${zone.reentries} reentries after each take profit',
                style: text.bodySmall?.copyWith(color: tokens.textSecondary),
              ),
            if (zone.lastReason != null)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.xs),
                child: Text(zone.lastReason!, style: text.bodySmall?.copyWith(color: tokens.brand)),
              ),
            if (!busy) ...[
              const SizedBox(height: AppSpacing.sm),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (!zone.isFinished)
                    OutlinedButton(
                      key: ValueKey(zone.isPaused ? 'zone-resume-${zone.zoneId}' : 'zone-pause-${zone.zoneId}'),
                      onPressed: zone.isPaused ? onResume : onPause,
                      child: Text(zone.isPaused ? 'Resume' : 'Pause'),
                    ),
                  const SizedBox(width: AppSpacing.sm),
                  TextButton(
                    key: ValueKey('zone-remove-${zone.zoneId}'),
                    onPressed: onRemove,
                    style: TextButton.styleFrom(foregroundColor: tokens.negative),
                    child: const Text('Remove'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
