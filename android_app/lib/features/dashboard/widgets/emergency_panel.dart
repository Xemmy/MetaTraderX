import 'package:flutter/material.dart';

import '../../../core/models/basket_status.dart';
import '../../../core/models/emergency_halt.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/theme_context.dart';
import '../../../widgets/confirm_destructive_action.dart';

/// The RED danger zone body: Close All, Nuke All, Reverse All Positions, and
/// Panic Break-Even. Kept separate from [EmergencyActionsPanel] (Cancel
/// Pendings/Scale Out/Modify SL-TP/standing rules) so the most
/// destructive, no-second-chance actions get their own unmistakable
/// styling instead of blending in with routine basket controls.
///
/// Renders nothing while [expanded] is false, and renders no header of its
/// own -- the caller (the Positions tab) shows this alongside Basket
/// Control's body, both driven by a shared row of [PanelToggleHeader]s so
/// the two headers can sit side-by-side while each body still gets full
/// width. Collapsed by default at the call site, matching this panel's
/// previous `ExpansionTile`-based behaviour.
///
/// Every action here is scoped on the EA side by the Basket Command Scope
/// (BridgeEA.mq5's `IsCommandableMagic`), which by default means it only ever
/// touches a position or order this EA opened. [basketScope] carries what the
/// EA is actually running so each confirmation names the trades it will hit --
/// these dialogs used to say "every position this EA owns" unconditionally,
/// which was right for the default and became a lie the moment the scope
/// widened.
class EmergencyPanel extends StatelessWidget {
  const EmergencyPanel({
    super.key,
    required this.expanded,
    required this.connected,
    this.lockoutActive = false,
    this.basketScope = BasketCommandScope.eaOnly,
    this.onCloseAll,
    this.onNukeAll,
    this.onReverseAll,
    this.onPanicBreakeven,
    this.onResetSafetyLockout,
    this.lastLockoutReset,
  });

  /// Whether the body renders at all -- see the class doc.
  final bool expanded;

  final bool connected;

  /// Which positions the EA will let these commands act on. Defaults to the
  /// narrowest scope, which is also what an EA build predating the field does.
  final BasketCommandScope basketScope;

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

  /// The most recent SAFETY_LOCKOUT_CLEARED this session has seen, if any --
  /// shown as a small "last reset" note so a trader who reset after
  /// manually closing a hedge can see where the new peak/floor landed
  /// without having to remember the dialog they confirmed a moment ago.
  final SafetyLockoutResetInfo? lastLockoutReset;

  @override
  Widget build(BuildContext context) {
    if (!expanded) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final tokens = context.tokens;
    final isDark = theme.brightness == Brightness.dark;
    final dangerColor = tokens.negative;
    // Dark mode gets a subtle dark-red tint card instead of the bright
    // pastel pink fill, which glares badly against a dark surface screen.
    final panelFill = isDark
        ? tokens.surfaceRaised
        : tokens.fillOf(dangerColor);
    final borderColor = tokens.strokeOf(dangerColor);

    return Theme(
      data: theme.copyWith(dividerColor: AppColors.transparent),
      child: Container(
        decoration: BoxDecoration(
          color: panelFill,
          border: Border.all(color: borderColor, width: 1.5),
          borderRadius: BorderRadius.circular(12),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (lastLockoutReset != null) ...[
                _LastResetNote(info: lastLockoutReset!),
                const SizedBox(height: 12),
              ],
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: dangerColor,
                      side: BorderSide(color: dangerColor),
                    ),
                    icon: const Icon(Icons.close),
                    label: const Text('Close All'),
                    onPressed: connected
                        ? () => _confirm(
                            context,
                            'Close All',
                            'Force-closes at market every open position ${basketScope.describeTargets}.',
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
                            'Cancels every pending order and force-closes every open position '
                                '${basketScope.describeTargets}. This cannot be undone.',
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
                            'Closes every open position ${basketScope.describeTargets} and immediately '
                                'reopens the same volume on the OPPOSITE side, mirroring each one\'s '
                                'stop-loss distance onto the new entry. A position with no stop loss to '
                                'mirror is closed but not reopened.',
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
                            'Immediately moves the stop loss of every currently-winning position '
                                '${basketScope.describeTargets} to its own fee-inclusive breakeven '
                                '(entry + spread + commission + swap). Positions still underwater '
                                'relative to their own fees are left untouched.'
                                '${basketScope.includesManual ? ' A hand-opened trade with no stop loss '
                                          'gets one for the first time.' : ''}',
                            onPanicBreakeven,
                          )
                        : null,
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: dangerColor,
                      side: BorderSide(color: dangerColor),
                    ),
                    icon: const Icon(Icons.lock_open),
                    label: const Text('Reset Safety Lockout'),
                    onPressed: connected && lockoutActive
                        ? () => _confirm(
                            context,
                            'Reset Safety Lockout',
                            'Unlatches the EA\'s equity kill-switch so trading resumes. The guard re-arms '
                                'from your CURRENT equity, not the pre-drawdown peak -- so the next drawdown '
                                'limit is measured from this lower balance. Reactivates immediately: the '
                                'very next tick is already measured against the new floor.',
                            onResetSafetyLockout,
                          )
                        : null,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Delegates to the shared [confirmDestructiveAction] so this panel, the
  /// Basket Control panel and the AppBar's PANIC button all present the same
  /// dialog. Appearance here is unchanged -- `danger: true` is the default and
  /// reproduces the red confirm button this panel already used.
  Future<void> _confirm(
    BuildContext context,
    String title,
    String body,
    VoidCallback? action,
  ) async {
    if (await confirmDestructiveAction(context, title: title, body: body)) {
      action?.call();
    }
  }
}

/// Small "last reset" caption shown above the danger-zone buttons when
/// [EmergencyPanel.lastLockoutReset] is set -- answers "when did protection
/// reactivate and from what peak" without the trader needing to recall the
/// confirmation dialog they already dismissed.
class _LastResetNote extends StatelessWidget {
  const _LastResetNote({required this.info});

  final SafetyLockoutResetInfo info;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final previous = info.previousPeakEquity;
    final text = previous == null
        ? 'Last reset: protection is live again, new peak ${info.peakEquity.toStringAsFixed(2)}.'
        : 'Last reset: peak ${previous.toStringAsFixed(2)} → ${info.peakEquity.toStringAsFixed(2)}. '
            'Protection reactivated immediately.';
    return Row(
      children: [
        Icon(Icons.history, size: 16, color: theme.colorScheme.onSurfaceVariant),
        const SizedBox(width: 6),
        Expanded(
          child: Text(text, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        ),
      ],
    );
  }
}
