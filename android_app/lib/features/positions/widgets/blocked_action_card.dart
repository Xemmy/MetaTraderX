import 'package:flutter/material.dart';

import '../../../core/models/blocked_action.dart';
import '../../../core/theme/theme_context.dart';

/// One card for anything the system is holding back: a grid the EA parked
/// (Distance-Aware Grid Deployment Guard) or a command a bridge guard
/// refused. Both offer the same escape hatch — "Trade Anyway" — behind a
/// confirmation that names exactly which guard is being overridden.
///
/// Deliberately generic. A future overridable guard needs its code added to
/// [kOverridableGuardCodes] and to the bridge's own allow-list; this widget
/// renders it with no change, because it shows the guard's own `reason`
/// text verbatim rather than a hard-coded message per guard.
class BlockedActionCard extends StatelessWidget {
  const BlockedActionCard({
    super.key,
    required this.title,
    required this.reason,
    required this.guardCode,
    required this.onDismiss,
    this.onTradeAnyway,
    this.onResetDailyLossLimit,
    this.detail,
  });

  /// Constructs the card for a rejected command.
  factory BlockedActionCard.forBlocked({
    required BlockedAction blocked,
    required VoidCallback onDismiss,
    VoidCallback? onTradeAnyway,
    VoidCallback? onResetDailyLossLimit,
  }) {
    return BlockedActionCard(
      title: 'Deploy blocked',
      reason: blocked.reason,
      guardCode: blocked.code,
      detail: blocked.deployId,
      onDismiss: onDismiss,
      onTradeAnyway: blocked.overridable ? onTradeAnyway : null,
      // Offered regardless of [BlockedAction.overridable]: this is not a
      // per-order bypass (the guard stays on and judges the next order
      // normally) -- it clears the bridge's own realized-loss tally so the
      // block lifts, which is a deliberate reset action, not an override.
      onResetDailyLossLimit: blocked.code == 'DAILY_LOSS_LIMIT_EXCEEDED' ? onResetDailyLossLimit : null,
    );
  }

  /// Constructs the card for a grid the EA registered but parked.
  factory BlockedActionCard.forPending({
    required PendingDeploy pending,
    required VoidCallback onDismiss,
    VoidCallback? onTradeAnyway,
  }) {
    final warning = pending.lastWarning;
    return BlockedActionCard(
      title: 'Grid pending — waiting for price',
      reason: warning == null
          ? 'Registered but not placed: the market was trending and the range is still clear of price. '
              'It activates on its own once price reaches the range and the trend has cooled.'
          : '${warning.reason} (ADX ${warning.adx.toStringAsFixed(1)}). Price has reached the range, but the '
              'trend re-check is still blocking activation.',
      guardCode: 'MARKET_REGIME_TRENDING',
      detail: pending.deployId,
      onDismiss: onDismiss,
      onTradeAnyway: onTradeAnyway,
    );
  }

  final String title;
  final String reason;
  final String guardCode;

  /// The deployId, shown small so a specific grid can be identified when
  /// more than one is parked.
  final String? detail;

  final VoidCallback onDismiss;

  /// Null hides the button entirely — which is what a non-overridable guard
  /// (drawdown, daily loss, margin, grid risk, slippage) must get.
  final VoidCallback? onTradeAnyway;

  /// Only set for a DAILY_LOSS_LIMIT_EXCEEDED block: clears the bridge's
  /// realized-loss ledger for this account (RESET_DAILY_LOSS_LIMIT) so the
  /// block lifts now instead of waiting out the rolling 24h window. Distinct
  /// from [onTradeAnyway] -- this does not bypass the guard for one order,
  /// it resets the guard's own memory, so every future order is still
  /// judged normally against a clean slate.
  final VoidCallback? onResetDailyLossLimit;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final isDark = theme.brightness == Brightness.dark;
    final accent = tokens.brand;
    final fill = isDark ? tokens.surfaceRaised : tokens.fillOf(accent);

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: fill,
        border: Border.all(color: accent),
        borderRadius: BorderRadius.circular(12),
      ),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.pause_circle_outline, color: accent, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(title, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold)),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(reason, style: theme.textTheme.bodySmall),
          if (detail != null) ...[
            const SizedBox(height: 4),
            Text(detail!, style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.outline)),
          ],
          const SizedBox(height: 4),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(onPressed: onDismiss, child: const Text('Dismiss')),
              if (onResetDailyLossLimit != null)
                FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: accent),
                  onPressed: () => _confirmResetDailyLossLimit(context),
                  child: const Text('Reset Daily Limit'),
                ),
              if (onTradeAnyway != null)
                FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: accent),
                  onPressed: () => _confirm(context),
                  child: const Text('Trade Anyway'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _confirmResetDailyLossLimit(BuildContext context) async {
    final accent = context.tokens.brand;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Reset daily loss limit?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(reason),
            const SizedBox(height: 12),
            const Text(
              'This clears the bridge\'s record of today\'s realized losses for this account. '
              'New orders are allowed again immediately. Your drawdown, margin and grid-risk '
              'protections still apply.',
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: accent),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Reset'),
          ),
        ],
      ),
    );
    if (confirmed == true) onResetDailyLossLimit?.call();
  }

  Future<void> _confirm(BuildContext context) async {
    final accent = context.tokens.brand;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Trade anyway?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(reason),
            const SizedBox(height: 12),
            Text('Overriding: $guardCode', style: const TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            const Text(
              'Only this guard is bypassed. Your drawdown, daily-loss, grid-risk and margin '
              'protections still apply and can still block the trade.',
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: accent),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Trade Anyway'),
          ),
        ],
      ),
    );
    if (confirmed == true) onTradeAnyway?.call();
  }
}
