import 'package:flutter/material.dart';

import '../core/theme/theme_context.dart';
import 'status_pill.dart';

/// DEMO / LIVE label for an account, from ACCOUNT_INFO's `tradeMode`
/// ([AccountInfoPayload.isDemo]).
///
/// LIVE is painted in the negative token on purpose: it is the case where a
/// mistaken tap costs real money, so it is the one that should catch the eye.
/// A null [isDemo] (an EA build older than 4.23 that doesn't report the mode)
/// shows a neutral "?" rather than guessing either way.
class AccountModeBadge extends StatelessWidget {
  const AccountModeBadge({super.key, required this.isDemo});

  final bool? isDemo;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final (label, accent, tooltip) = switch (isDemo) {
      true => ('DEMO', tokens.brand, 'Demo account -- no real money at stake'),
      false => ('LIVE', tokens.negative, 'Live account -- real money'),
      null => ('?', tokens.textSecondary, 'Account type unknown -- update the EA to 4.23 or later'),
    };
    return Tooltip(
      message: tooltip,
      child: StatusPill(key: const ValueKey('account-mode-badge'), label: label, accent: accent),
    );
  }
}
