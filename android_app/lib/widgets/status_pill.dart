import 'package:flutter/material.dart';

import '../core/theme/app_spacing.dart';
import '../core/theme/theme_context.dart';

/// A small rounded, low-opacity-filled status label -- "Stale", "Connected",
/// "Armed" and the like -- tinted by a single [accent] token colour via
/// `AppTokens.fillOf`/`strokeOf` rather than a bespoke `Chip`/`Container`
/// per call site.
class StatusPill extends StatelessWidget {
  const StatusPill({super.key, required this.label, required this.accent});

  final String label;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm, vertical: 2),
      decoration: BoxDecoration(
        color: tokens.fillOf(accent),
        border: Border.all(color: tokens.strokeOf(accent)),
        borderRadius: AppRadius.pillShape,
      ),
      child: Text(label, style: context.text.labelSmall?.copyWith(color: accent)),
    );
  }
}
