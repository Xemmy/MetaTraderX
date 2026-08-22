import 'package:flutter/material.dart';

import '../../../core/models/emergency_halt.dart';
import '../../../core/theme/theme_context.dart';

/// Phase RISK Safety Lockout: a red banner shown across the trading
/// overlay/app header the instant the EA's local hard equity kill-switch
/// (or the VPS bridge's own drawdown/daily-loss guards, surfaced the same
/// way) has fired for the selected account. Every open position has
/// already been force-closed by the time this shows.
///
/// With [onReset] supplied it also carries the way out: a Reset button that
/// sends RESET_SAFETY_LOCKOUT, unlatching the EA's kill-switch so trading
/// resumes. Omit [onReset] to render the notice alone.
class SafetyLockoutBanner extends StatelessWidget {
  const SafetyLockoutBanner({super.key, required this.status, this.onReset, this.liveEquity});

  final EmergencyHaltStatus status;

  /// Fires only after the trader confirms the dialog. Null hides the button
  /// entirely.
  final VoidCallback? onReset;

  /// Current account equity, preferred over [EmergencyHaltStatus.equity]
  /// (which is frozen at the moment the halt fired) when showing the floor
  /// the guard will re-arm at -- the EA re-seeds from live equity, so this
  /// is the number that actually matters.
  final double? liveEquity;

  /// True when [EmergencyHaltStatus.maxDrawdownPercent] is 0 -- an EA build
  /// old enough to omit the field (fromJson's `?? 0` fallback), never a
  /// genuine trip: `CheckEquityKillSwitch` early-returns before it can fire
  /// while the ceiling is disabled, so a real trip always carries the
  /// positive percent that caused it. Guards the reset dialog's floor math
  /// from the same "0 means no drawdown budget left" landmine documented in
  /// docs/DRAWDOWN_AND_LOTCAP_PLAN.md, rather than promising a floor equal
  /// to current equity (which would re-trip on the very next tick).
  bool get _limitUnknown => status.maxDrawdownPercent <= 0;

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
                _limitUnknown
                    ? 'SAFETY LOCKOUT ACTIVE -- ${status.reason} (${status.drawdownPercent.toStringAsFixed(1)}% drawdown). '
                        'All positions closed; new orders are blocked.'
                    : 'SAFETY LOCKOUT ACTIVE -- ${status.reason} (${status.drawdownPercent.toStringAsFixed(1)}% drawdown, limit '
                        '${status.maxDrawdownPercent.toStringAsFixed(1)}%). All positions closed; new orders are blocked.',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onError, fontWeight: FontWeight.bold),
              ),
            ),
            if (onReset != null) ...[
              const SizedBox(width: 8),
              TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: theme.colorScheme.error,
                  backgroundColor: theme.colorScheme.onError,
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: () => _confirmReset(context),
                child: const Text('Reset'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _confirmReset(BuildContext context) async {
    final equity = liveEquity ?? status.equity;
    final limitUnknown = _limitUnknown;
    final newFloor = limitUnknown ? null : equity * (1 - status.maxDrawdownPercent / 100);
    final dangerColor = context.tokens.negative;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Reset safety lockout?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              limitUnknown
                  ? 'The kill-switch fired at ${status.drawdownPercent.toStringAsFixed(1)}% drawdown.'
                  : 'The kill-switch fired at ${status.drawdownPercent.toStringAsFixed(1)}% drawdown '
                      '(limit ${status.maxDrawdownPercent.toStringAsFixed(1)}%).',
            ),
            const SizedBox(height: 12),
            _DialogRow(label: 'Equity now', value: equity.toStringAsFixed(2)),
            if (newFloor != null)
              _DialogRow(
                label: 'New floor',
                value: '${newFloor.toStringAsFixed(2)}  (-${status.maxDrawdownPercent.toStringAsFixed(1)}%)',
              ),
            const SizedBox(height: 12),
            Text(
              limitUnknown
                  ? 'This EA build did not report the ceiling that fired, so no equity floor can be '
                      'shown here -- check Settings -> EA Tuning -> Kill Switch for the value actually '
                      'running before resetting. Trading resumes immediately.'
                  : 'The guard re-arms from your current equity, not the old peak -- so the next '
                      'drawdown limit is measured from this lower balance. Trading resumes immediately.',
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: dangerColor),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Reset'),
          ),
        ],
      ),
    );
    if (confirmed == true) onReset?.call();
  }
}

class _DialogRow extends StatelessWidget {
  const _DialogRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: theme.textTheme.bodySmall),
          Text(value, style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }
}
