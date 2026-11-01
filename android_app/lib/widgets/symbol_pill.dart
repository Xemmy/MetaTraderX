import 'package:flutter/material.dart';

import '../core/theme/app_colors.dart';

/// Cross-fades between a form's full-size symbol field and its slim
/// [SymbolPill]: the outgoing one drifts up as it fades, the incoming one
/// settles in from slightly above, and the row's height animates, so the
/// controls below slide up into the space it gave back.
///
/// Shared by the Manual, Grid and Max Lot forms so the three behave the same.
class SymbolFieldSwitcher extends StatelessWidget {
  const SymbolFieldSwitcher({super.key, required this.compact, required this.child});

  /// Whether [child] is the compact pill. Changing it triggers the animation.
  final bool compact;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedSize(
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOut,
      alignment: Alignment.topLeft,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 250),
        switchInCurve: Curves.easeOut,
        switchOutCurve: Curves.easeIn,
        layoutBuilder: (current, previous) => Stack(
          alignment: Alignment.topLeft,
          children: [...previous, ?current],
        ),
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: SlideTransition(
            position: Tween<Offset>(begin: const Offset(0, -0.4), end: Offset.zero).animate(animation),
            child: child,
          ),
        ),
        child: KeyedSubtree(key: ValueKey(compact ? 'symbol-compact' : 'symbol-full'), child: child),
      ),
    );
  }
}

/// The highlighted 32 px pill a chosen symbol collapses into: primary border,
/// light primary wash, bold primary text. Tapping it reopens the picker.
class SymbolPill extends StatelessWidget {
  const SymbolPill({super.key, required this.symbol, required this.onTap, this.inkKey});

  final String symbol;
  final VoidCallback? onTap;

  /// Key for the tappable, so tests and callers find the same target in the
  /// compact and full states.
  final Key? inkKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final radius = BorderRadius.circular(20);
    return Material(
      color: AppColors.transparent,
      child: InkWell(
        key: inkKey,
        borderRadius: radius,
        onTap: onTap,
        child: Container(
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: scheme.primary.withValues(alpha: 0.12),
            border: Border.all(color: scheme.primary, width: 1.5),
            borderRadius: radius,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.search, size: 16, color: scheme.primary),
              const SizedBox(width: 6),
              Text(
                symbol,
                style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold, color: scheme.primary),
              ),
              Icon(Icons.arrow_drop_down, color: scheme.primary),
            ],
          ),
        ),
      ),
    );
  }
}
