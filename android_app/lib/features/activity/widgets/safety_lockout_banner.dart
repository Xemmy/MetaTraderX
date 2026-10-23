import 'package:flutter/material.dart';

import '../../../core/models/basket_status.dart';
import '../../../core/models/emergency_halt.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/price_format.dart';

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
  const SafetyLockoutBanner({
    super.key,
    required this.status,
    this.onReset,
    this.liveEquity,
    this.netExposure = const [],
  });

  final EmergencyHaltStatus status;

  /// Fires only after the trader confirms the dialog. Null hides the button
  /// entirely.
  final VoidCallback? onReset;

  /// Current account equity, preferred over [EmergencyHaltStatus.equity]
  /// (which is frozen at the moment the halt fired) when showing the floor
  /// the guard will re-arm at -- the EA re-seeds from live equity, so this
  /// is the number that actually matters.
  final double? liveEquity;

  /// Every open position was force-closed by the time this banner shows, so
  /// this is normally empty -- but a hedge the trader re-opened by hand
  /// after the trip (the "I closed the hedge manually" scenario) still
  /// shows up here, and the reset dialog is exactly where "what price makes
  /// this flat" matters most. See [BasketStatusPayload.netExposure].
  final List<SymbolNetExposure> netExposure;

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
            if (netExposure.isNotEmpty) ...[
              const SizedBox(height: 12),
              const Divider(height: 1),
              const SizedBox(height: 8),
              Text('Open exposure', style: Theme.of(context).textTheme.labelMedium),
              const SizedBox(height: 4),
              ...netExposure.map((e) => _ExposureRow(exposure: e)),
            ],
            const SizedBox(height: 12),
            Text(
              limitUnknown
                  ? 'This EA build did not report the ceiling that fired, so no equity floor can be '
                      'shown here -- check Settings -> Risk & automation -> Kill Switch for the value actually '
                      'running before resetting. Protection reactivates immediately on reset.'
                  : 'The guard re-arms from your current equity, not the old peak -- so the next '
                      'drawdown limit is measured from this lower balance. Protection reactivates '
                      'immediately -- the very next tick is already measured against the new floor above.',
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

/// One symbol's buy/sell lot split and breakeven/trigger price, in the reset
/// dialog's "Open exposure" section. Answers, for a mixed basket like
/// 0.90 lot sell + 1.00 lot buy, what price gets it back to flat -- and for
/// a fully-hedged one, that no price does, only a fixed locked result.
class _ExposureRow extends StatelessWidget {
  const _ExposureRow({required this.exposure});

  final SymbolNetExposure exposure;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final labelStyle = theme.textTheme.bodySmall;
    final valueStyle = theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.bold);
    final digits = guessPriceDigits(exposure.currentPrice);

    final String detail;
    if (exposure.isFullyHedged) {
      final locked = exposure.lockedPnl;
      detail = locked == null
          ? 'fully hedged -- P&L locked regardless of price'
          : 'fully hedged -- locked ${locked > 0 ? '+' : ''}${locked.toStringAsFixed(2)} regardless of price';
    } else {
      final breakeven = exposure.breakevenPrice!.toStringAsFixed(digits);
      final trigger = exposure.killSwitchTriggerPrice;
      detail = trigger == null
          ? 'breakeven ≈ $breakeven'
          : 'breakeven ≈ $breakeven, kill-switch ≈ ${trigger.toStringAsFixed(digits)}';
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(exposure.symbol, style: valueStyle),
              Text(
                '${exposure.buyLots.toStringAsFixed(2)} buy / ${exposure.sellLots.toStringAsFixed(2)} sell '
                '(net ${exposure.netLots.abs().toStringAsFixed(2)} ${exposure.netSide.wireValue})',
                style: labelStyle,
              ),
            ],
          ),
          Text(detail, style: labelStyle),
        ],
      ),
    );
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
