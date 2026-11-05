import 'package:flutter/widgets.dart';

import '../core/theme/app_spacing.dart';
import '../core/theme/theme_context.dart';

/// A one-shot tint behind a live figure that has just moved: the positive
/// colour when it rose, the negative colour when it fell, fading out over
/// [AppMotion.flash]. The quote-board idiom, so a trader can feel which way
/// the money went without reading the digits.
///
/// Rules it keeps (docs/DESIGN_SYSTEM.md, "Feel"):
/// - **Only a change flashes.** The value is compared in [didUpdateWidget];
///   an equal value, an unknown one (`null`, rendered as `--` elsewhere), or a
///   different [identity] (a list row now showing another position) does
///   nothing. So does the first build.
/// - **It ends.** One forward run per change, never a loop; a screen whose
///   numbers stand still schedules no frames.
/// - **Opacity only**, behind a [RepaintBoundary], so a flash repaints this
///   figure and nothing around it.
/// - **Reduce motion lands on the final frame**, which is no tint at all.
/// - **Zero layout cost.** The tint bleeds outside the child by [bleed]
///   without taking space, and the child gets exactly the constraints it
///   would have had without this wrapper.
class LiveFlash extends StatefulWidget {
  const LiveFlash({
    super.key,
    required this.value,
    required this.child,
    this.identity,
    this.borderRadius,
    this.bleed = const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
  });

  /// The figure [child] shows. `null` is "unknown" and never flashes.
  final double? value;

  /// What the figure belongs to (a ticket, an account id). When it changes
  /// the widget is showing something else, not a moved value, so it does
  /// not flash.
  final Object? identity;

  /// The tint's corners; the design's chip radius when omitted.
  final BorderRadius? borderRadius;

  /// How far the tint reaches past the child's edges.
  final EdgeInsets bleed;

  final Widget child;

  @override
  State<LiveFlash> createState() => _LiveFlashState();
}

class _LiveFlashState extends State<LiveFlash> with SingleTickerProviderStateMixin {
  // Starts completed: at rest the tint is fully faded out.
  late final AnimationController _controller = AnimationController(vsync: this, duration: AppMotion.flash, value: 1);
  late final Animation<double> _opacity = Tween<double>(
    begin: 1,
    end: 0,
  ).animate(CurvedAnimation(parent: _controller, curve: Curves.easeOutCubic));
  bool _rose = true;

  @override
  void didUpdateWidget(covariant LiveFlash oldWidget) {
    super.didUpdateWidget(oldWidget);
    final before = oldWidget.value;
    final after = widget.value;
    if (before == null || after == null) return;
    if (oldWidget.identity != widget.identity) return;
    final delta = after - before;
    if (delta.abs() < 1e-9) return;
    if (context.reduceMotion) return;
    _rose = delta > 0;
    _controller.forward(from: 0);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final accent = _rose ? tokens.positive : tokens.negative;
    final radius = widget.borderRadius ?? context.shape.chipRadius;
    final bleed = widget.bleed;
    return RepaintBoundary(
      child: Stack(
        clipBehavior: Clip.none,
        fit: StackFit.passthrough,
        children: [
          Positioned(
            left: -bleed.left,
            top: -bleed.top,
            right: -bleed.right,
            bottom: -bleed.bottom,
            child: IgnorePointer(
              child: FadeTransition(
                opacity: _opacity,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: tokens.fillOf(accent),
                    borderRadius: radius,
                    border: Border.all(color: tokens.strokeOf(accent)),
                  ),
                ),
              ),
            ),
          ),
          widget.child,
        ],
      ),
    );
  }
}
