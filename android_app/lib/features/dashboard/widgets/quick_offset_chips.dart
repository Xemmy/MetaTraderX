import 'package:flutter/material.dart';

/// Row of tappable point-distance presets (e.g. "20 pts", "50 pts") for
/// quickly filling a price/points field instead of typing it by hand.
/// Purely presentational -- callers decide what a tap actually means (an
/// absolute points value, a price offset from bid/ask, a range half-width,
/// ...) via [onSelected].
class QuickOffsetChips extends StatelessWidget {
  const QuickOffsetChips({super.key, required this.offsets, required this.onSelected, this.label});

  final List<double> offsets;
  final ValueChanged<double> onSelected;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (label != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(label!, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline)),
          ),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final offset in offsets)
              ActionChip(
                label: Text('${offset % 1 == 0 ? offset.toStringAsFixed(0) : offset.toStringAsFixed(1)} pts'),
                onPressed: () => onSelected(offset),
              ),
          ],
        ),
      ],
    );
  }
}
