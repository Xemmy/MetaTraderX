import 'package:flutter/material.dart';

import '../core/feedback/app_haptics.dart';
import '../core/theme/theme_context.dart';

/// The one confirmation dialog every destructive control in this app goes
/// through.
///
/// This exists because the pattern was written twice already -- once in
/// `emergency_panel.dart` and once in `emergency_actions_panel.dart` -- and
/// the third caller (the AppBar's PANIC button) was written ZERO times: it
/// fired NUKE_ALL, which cancels every pending order and force-closes every
/// position, on a single tap with no confirmation at all, from the AppBar of
/// all five tabs, beside the account dropdown. The most destructive control
/// in the product was the only unprotected one.
///
/// So the rule this file exists to enforce: a control that closes, cancels or
/// reverses a position goes through here. Not "should" -- does. The audit
/// table in android_app/README.md lists every such command and is the thing
/// to update when a new one is added.
///
/// [body] should name what will actually happen -- counts, symbols, money --
/// rather than asking a generic "are you sure?". A trader who is about to
/// close everything deserves to read what "everything" currently means, and
/// the numbers are already in hand from BASKET_STATUS at every call site.
///
/// [danger] paints the confirm button red. It defaults to true because
/// everything routed here is by definition destructive; the one caller that
/// passes false (`EmergencyActionsPanel`) does so only to preserve its
/// existing appearance for routine basket controls that sit alongside genuinely
/// dangerous ones.
Future<bool> confirmDestructiveAction(
  BuildContext context, {
  required String title,
  required String body,
  String? confirmLabel,
  bool danger = true,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text('$title?'),
      content: Text(body),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: danger
              ? FilledButton.styleFrom(backgroundColor: context.tokens.negative)
              : null,
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: Text(confirmLabel ?? title),
        ),
      ],
    ),
  );
  // showDialog resolves to null when dismissed by tapping outside or by the
  // system back gesture. Both mean "no" -- never treat an absent answer as
  // consent for something that closes positions.
  if (confirmed != true) return false;
  // Felt, not just seen: the heavy pulse is the app's "something is about to
  // close" (core/feedback/app_haptics.dart). A routine control gets the
  // lighter "sent" pulse instead.
  if (danger) {
    AppHaptics.alarm();
  } else {
    AppHaptics.commit();
  }
  return true;
}
