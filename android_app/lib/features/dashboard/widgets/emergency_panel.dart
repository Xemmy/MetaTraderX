import 'package:flutter/material.dart';

import '../../../core/models/basket_status.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/theme_context.dart';
import '../../../widgets/confirm_destructive_action.dart';

/// The RED danger zone, collapsed by default to prevent accidental
/// triggers: Close All, Nuke All, Reverse All Positions, and Panic
/// Break-Even. Kept separate from [EmergencyActionsPanel] (Cancel
/// Pendings/Scale Out/Modify SL-TP/standing rules) so the most
/// destructive, no-second-chance actions get their own unmistakable
/// styling instead of blending in with routine basket controls.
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
    required this.connected,
    this.lockoutActive = false,
    this.basketScope = BasketCommandScope.eaOnly,
    this.onCloseAll,
    this.onNukeAll,
    this.onReverseAll,
    this.onPanicBreakeven,
    this.onResetSafetyLockout,
  });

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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final isDark = theme.brightness == Brightness.dark;
    final dangerColor = tokens.negative;
    // Dark mode gets a subtle dark-red tint card instead of the bright
    // pastel pink fill, which glares badly against a dark surface screen.
    final panelFill = isDark ? tokens.surfaceRaised : tokens.fillOf(dangerColor);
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
        child: ExpansionTile(
          initiallyExpanded: false,
          leading: Icon(Icons.warning_amber_rounded, color: dangerColor),
          iconColor: dangerColor,
          collapsedIconColor: dangerColor,
          title: Text(
            'Emergency Actions',
            style: theme.textTheme.titleMedium?.copyWith(color: dangerColor, fontWeight: FontWeight.bold),
          ),
          subtitle: Text(
            'Close All · Nuke All · Reverse All · Panic Break-Even · Reset Lockout',
            style: theme.textTheme.bodySmall?.copyWith(color: dangerColor),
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

  /// Delegates to the shared [confirmDestructiveAction] so this panel, the
  /// Basket Control panel and the AppBar's PANIC button all present the same
  /// dialog. Appearance here is unchanged -- `danger: true` is the default and
  /// reproduces the red confirm button this panel already used.
  Future<void> _confirm(BuildContext context, String title, String body, VoidCallback? action) async {
    if (await confirmDestructiveAction(context, title: title, body: body)) {
      action?.call();
    }
  }
}
