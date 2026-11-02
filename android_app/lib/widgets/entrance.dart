import 'package:flutter/widgets.dart';

import '../core/theme/app_spacing.dart';
import '../core/theme/theme_context.dart';

/// Remembers which entrance animations have already played this launch, so
/// a screen rises into place the first time it is shown and never again on
/// a later visit (a repeat would be motion for its own sake, and frames the
/// battery pays for).
abstract final class EntranceRegistry {
  static final Set<String> _played = {};

  /// True the first time [key] is claimed in this process, false after.
  static bool claim(String key) => _played.add(key);

  @visibleForTesting
  static void reset() => _played.clear();
}

/// Fades [child] in while lifting it 10 px, after [index] stagger steps --
/// transform and opacity only, so it never relayouts. Plays once per
/// [registryKey] per launch, and not at all with reduce-motion on or when
/// the design has no entrance ornament.
class EntranceReveal extends StatefulWidget {
  const EntranceReveal({super.key, required this.registryKey, required this.index, required this.child});

  final String registryKey;
  final int index;
  final Widget child;

  @override
  State<EntranceReveal> createState() => _EntranceRevealState();
}

class _EntranceRevealState extends State<EntranceReveal> with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  Animation<double>? _progress;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_controller != null) return;
    if (!context.ornament.entrance || context.reduceMotion) return;
    if (!EntranceRegistry.claim(widget.registryKey)) return;

    final steps = widget.index.clamp(0, AppMotion.revealStaggerSteps);
    final delay = AppMotion.revealStagger * steps;
    final total = delay + AppMotion.reveal;
    final controller = AnimationController(vsync: this, duration: total);
    _controller = controller;
    _progress = CurvedAnimation(
      parent: controller,
      curve: Interval(delay.inMicroseconds / total.inMicroseconds, 1, curve: Curves.easeOutCubic),
    );
    controller.forward();
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final progress = _progress;
    if (progress == null) return widget.child;
    return FadeTransition(
      opacity: progress,
      child: AnimatedBuilder(
        animation: progress,
        builder: (context, child) => Transform.translate(offset: Offset(0, 10 * (1 - progress.value)), child: child),
        child: widget.child,
      ),
    );
  }
}
