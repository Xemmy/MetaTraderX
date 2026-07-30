import 'package:flutter/material.dart';

import '../../../core/models/emergency_halt.dart';

/// Phase RISK Safety Lockout: a red banner shown across the trading
/// overlay/app header the instant the EA's local hard equity kill-switch
/// (or the VPS bridge's own drawdown/daily-loss guards, surfaced the same
/// way) has fired for the selected account. Every open position has
/// already been force-closed by the time this shows -- it's purely a
/// "trading is locked out, here's why" notice, not an action prompt.
class SafetyLockoutBanner extends StatelessWidget {
  const SafetyLockoutBanner({super.key, required this.status});

  final EmergencyHaltStatus status;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.error,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: theme.colorScheme.onError, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'SAFETY LOCKOUT ACTIVE -- ${status.reason} (${status.drawdownPercent.toStringAsFixed(1)}% drawdown, limit '
                '${status.maxDrawdownPercent.toStringAsFixed(1)}%). All positions closed; new orders are blocked.',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onError, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
