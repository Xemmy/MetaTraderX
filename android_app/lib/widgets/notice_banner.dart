import 'package:flutter/material.dart';

import '../core/theme/theme_context.dart';

enum NoticeSeverity { info, caution, danger }

/// A full-width, always-wrapping notice: icon + bold headline + optional
/// detail. For messages the trader has to be able to read in full -- a
/// size that was silently reduced, a trade that was blocked -- so it never
/// truncates with an ellipsis the way a single-line label would.
class NoticeBanner extends StatelessWidget {
  const NoticeBanner({
    super.key,
    required this.headline,
    this.detail,
    this.severity = NoticeSeverity.caution,
    this.margin = const EdgeInsets.only(top: 6),
  });

  final String headline;
  final String? detail;
  final NoticeSeverity severity;
  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final theme = Theme.of(context);
    final accent = switch (severity) {
      NoticeSeverity.info => tokens.textSecondary,
      NoticeSeverity.caution => tokens.brand,
      NoticeSeverity.danger => tokens.negative,
    };
    final icon = switch (severity) {
      NoticeSeverity.info => Icons.info_outline_rounded,
      NoticeSeverity.caution => Icons.shield_outlined,
      NoticeSeverity.danger => Icons.block_rounded,
    };
    return Container(
      width: double.infinity,
      margin: margin,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: tokens.fillOf(accent),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: tokens.strokeOf(accent), width: 1),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: accent),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  headline,
                  style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w700, color: accent),
                ),
                if (detail != null) ...[
                  const SizedBox(height: 2),
                  Text(detail!, style: theme.textTheme.bodySmall),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
