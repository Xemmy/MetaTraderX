import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// A full-width horizontal line pinned to a price, positioned by the
/// caller (via [Positioned]'s implicit `top` from an outer transform --
/// this widget itself just fills the row it's given). Dragging vertically
/// anywhere on the line reports the raw pixel delta upward; the caller
/// converts that to a price move via [PriceAxisMapper] so this widget
/// stays free of chart-scale knowledge.
///
/// Modeled on MT5/TradingView's own order-line convention: a dashed line
/// across the chart with a solid price tag at the end the trader drags.
class DraggableChartLine extends StatelessWidget {
  const DraggableChartLine({
    super.key,
    required this.label,
    required this.priceText,
    required this.color,
    this.editable = true,
    this.onDragDelta,
  });

  final String label;
  final String priceText;
  final Color color;
  final bool editable;
  final ValueChanged<double>? onDragDelta;

  /// Fixed hit-target height (fingertip-sized, per platform touch-target
  /// guidance) that the caller's [Positioned] offset math must agree with
  /// so a price still maps to this widget's vertical center rather than
  /// its top edge -- see ChartOrderOverlay's `positioned()` helper.
  static const double touchTargetHeight = 44;

  @override
  Widget build(BuildContext context) {
    final line = Row(
      children: [
        Expanded(child: _DashedLine(color: color)),
        const SizedBox(width: 4),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(4)),
          child: Text(
            '$label  $priceText',
            style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold),
          ),
        ),
      ],
    );

    if (!editable) {
      return SizedBox(height: touchTargetHeight, child: Center(child: Opacity(opacity: 0.85, child: line)));
    }

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onVerticalDragStart: (_) => HapticFeedback.selectionClick(),
      onVerticalDragUpdate: (details) => onDragDelta?.call(details.delta.dy),
      child: SizedBox(height: touchTargetHeight, child: Center(child: line)),
    );
  }
}

class _DashedLine extends StatelessWidget {
  const _DashedLine({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        const dashWidth = 6.0;
        const dashSpace = 4.0;
        final dashCount = (constraints.maxWidth / (dashWidth + dashSpace)).floor();
        return Flex(
          direction: Axis.horizontal,
          children: List.generate(
            dashCount,
            (_) => Padding(
              padding: const EdgeInsets.symmetric(horizontal: dashSpace / 2),
              child: Container(width: dashWidth, height: 1.5, color: color),
            ),
          ),
        );
      },
    );
  }
}
