import 'package:flutter/material.dart';

/// The RED danger zone, collapsed by default to prevent accidental
/// triggers: Close All, Nuke All, Reverse All Positions, and Panic
/// Break-Even. Kept separate from [EmergencyActionsPanel] (Cancel
/// Pendings/Scale Out/Modify SL-TP/standing rules) so the most
/// destructive, no-second-chance actions get their own unmistakable
/// styling instead of blending in with routine basket controls. Every
/// action here is magic-number scoped on the EA side (see
/// mt5_ea/BasketManager.mqh) -- it never touches a position/order this EA
/// doesn't own.
class EmergencyPanel extends StatelessWidget {
  const EmergencyPanel({
    super.key,
    required this.connected,
    this.lockoutActive = false,
    this.onCloseAll,
    this.onNukeAll,
    this.onReverseAll,
    this.onPanicBreakeven,
    this.onResetSafetyLockout,
  });

  final bool connected;

  /// Whether the EA's equity kill-switch is currently latched for this
  /// account. Gates the Reset Safety Lockout button -- there is nothing to
  /// reset otherwise, and offering it would invite pre-emptively clearing a
  /// guard that hasn't fired.
  final bool lockoutActive;

  final VoidCallback? onCloseAll;
  final VoidCallback? onNukeAll;
  final VoidCallback? onReverseAll;
  final VoidCallback? onPanicBreakeven;

  /// Unlatches the equity kill-switch after a MAX_DRAWDOWN halt. The banner
  /// at the top of the app carries the same action -- this is the copy for
  /// traders who go looking in the danger zone for it.
  final VoidCallback? onResetSafetyLockout;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final dangerColor = Colors.red.shade700;
    // Dark mode gets a subtle dark-red tint card instead of the bright
    // pastel pink fill, which glares badly against a dark surface screen.
    final panelFill = isDark ? const Color(0xFF2C1A1D) : Colors.red.shade50;
    final borderColor = isDark ? Colors.red.shade800 : dangerColor;
    final titleColor = isDark ? const Color(0xFFE1E1E1) : Colors.red.shade900;
    final subtitleColor = isDark ? const Color(0xFFA0A0A0) : dangerColor;

    return Theme(
      data: theme.copyWith(dividerColor: Colors.transparent),
      child: Container(
        decoration: BoxDecoration(
          color: panelFill,
          border: Border.all(color: borderColor, width: 1.5),
          borderRadius: BorderRadius.circular(12),
        ),
        clipBehavior: Clip.antiAlias,
        child: ExpansionTile(
          initiallyExpanded: false,
          leading: Icon(Icons.warning_amber_rounded, color: dangerColor),
          iconColor: dangerColor,
          collapsedIconColor: dangerColor,
          title: Text(
            'Emergency Actions',
            style: theme.textTheme.titleMedium?.copyWith(color: titleColor, fontWeight: FontWeight.bold),
          ),
          subtitle: Text(
            'Close All · Nuke All · Reverse All · Panic Break-Even · Reset Lockout',
            style: theme.textTheme.bodySmall?.copyWith(color: subtitleColor),
          ),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(foregroundColor: dangerColor, side: BorderSide(color: dangerColor)),
                    icon: const Icon(Icons.close),
                    label: const Text('Close All'),
                    onPressed: connected
                        ? () => _confirm(
                              context,
                              'Close All',
                              'Force-closes every open position this EA owns at market.',
                              onCloseAll,
                            )
                        : null,
                  ),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: dangerColor),
                    icon: const Icon(Icons.dangerous),
                    label: const Text('Nuke All'),
                    onPressed: connected
                        ? () => _confirm(
                              context,
                              'Nuke All',
                              'Cancels every pending order and force-closes every open position this EA '
                                  'owns. This cannot be undone.',
                              onNukeAll,
                            )
                        : null,
                  ),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: dangerColor),
                    icon: const Icon(Icons.swap_horiz),
                    label: const Text('Reverse All Positions'),
                    onPressed: connected
                        ? () => _confirm(
                              context,
                              'Reverse All Positions',
                              'Closes every open position this EA owns and immediately reopens the same '
                                  'volume on the OPPOSITE side, mirroring each one\'s stop-loss distance '
                                  'onto the new entry.',
                              onReverseAll,
                            )
                        : null,
                  ),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: dangerColor),
                    icon: const Icon(Icons.shield),
                    label: const Text('Panic Break-Even'),
                    onPressed: connected
                        ? () => _confirm(
                              context,
                              'Panic Break-Even',
                              'Immediately moves every currently-winning position\'s stop loss to its own '
                                  'fee-inclusive breakeven (entry + spread + commission + swap). Positions '
                                  'still underwater relative to their own fees are left untouched.',
                              onPanicBreakeven,
                            )
                        : null,
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(foregroundColor: dangerColor, side: BorderSide(color: dangerColor)),
                    icon: const Icon(Icons.lock_open),
                    label: const Text('Reset Safety Lockout'),
                    onPressed: connected && lockoutActive
                        ? () => _confirm(
                              context,
                              'Reset Safety Lockout',
                              'Unlatches the EA\'s equity kill-switch so trading resumes. The guard re-arms '
                                  'from your CURRENT equity, not the pre-drawdown peak -- so the next drawdown '
                                  'limit is measured from this lower balance.',
                              onResetSafetyLockout,
                            )
                        : null,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirm(BuildContext context, String title, String body, VoidCallback? action) async {
    final dangerColor = Colors.red.shade700;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('$title?'),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: dangerColor),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(title),
          ),
        ],
      ),
    );
    if (confirmed == true) action?.call();
  }
}
