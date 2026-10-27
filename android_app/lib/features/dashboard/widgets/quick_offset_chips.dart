import 'package:flutter/material.dart';

/// Row of tappable pip-distance presets (e.g. "20 pips", "50 pips") for
/// quickly filling a price/pips field instead of typing it by hand.
/// Purely presentational -- callers decide what a tap actually means (an
/// absolute pips value, a price offset from bid/ask, a range half-width,
/// ...) via [onSelected]. Values are pips, not raw MT5 points -- see
/// SymbolInfo.pipSize for why that distinction matters across brokers.
class QuickOffsetChips extends StatelessWidget {
  const QuickOffsetChips({super.key, required this.offsets, required this.onSelected, this.label, this.chipLabelBuilder, this.compact = false, this.onEdit});

  /// Non-null adds a trailing edit button after the chips (the presets are user-editable).
  final VoidCallback? onEdit;

  final List<double> offsets;
  final ValueChanged<double> onSelected;
  final String? label;

  /// Tighter chips for dense tickets (Manual); Grid keeps the default size.
  final bool compact;

  /// Overrides the default "X pips" chip text -- e.g. for a risk:reward
  /// ratio row where the offset values aren't a pips distance at all.
  final String Function(double offset)? chipLabelBuilder;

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
        // A Wrap here used to let a row of four-plus chips spill onto a
        // second line -- the last chip stranded alone under the others,
        // sprawling the form by a row it didn't need. Horizontally
        // scrolling instead keeps every preset row a single line, matching
        // how _CategoryChipRow already solves the identical problem for the
        // symbol picker's category row.
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final offset in offsets) ...[
                ActionChip(
                  visualDensity: compact ? VisualDensity.compact : null,
                  label: Text(
                    chipLabelBuilder != null
                        ? chipLabelBuilder!(offset)
                        : '${offset % 1 == 0 ? offset.toStringAsFixed(0) : offset.toStringAsFixed(1)} pips',
                  ),
                  onPressed: () => onSelected(offset),
                ),
                const SizedBox(width: 8),
              ],
              if (onEdit != null)
                ActionChip(
                  key: const ValueKey('quick-offset-edit'),
                  visualDensity: compact ? VisualDensity.compact : null,
                  avatar: const Icon(Icons.edit_outlined, size: 16),
                  label: const Text('Edit'),
                  tooltip: 'Edit preset widths',
                  onPressed: onEdit,
                ),
            ],
          ),
        ),
      ],
    );
  }
}
