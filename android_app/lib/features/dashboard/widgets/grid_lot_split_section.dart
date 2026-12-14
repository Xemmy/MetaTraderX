import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/models/grid_lot_split.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/theme_context.dart';
import 'feature_info_icon.dart';
import '../../../core/utils/input_formatters.dart';

/// "50 / 30 / 20" -- whole numbers when they are whole, one decimal otherwise.
String formatLotSplit(List<double> percents) =>
    percents.map((p) => p == p.roundToDouble() ? p.toStringAsFixed(0) : p.toStringAsFixed(1)).join(' / ');

/// The grid form's Lot split control: how the grid's lots are shared across
/// its levels (DEPLOY_STRATEGY_X.lotWeights).
///
/// Three layers, simplest first: one-tap presets that set the level count and
/// the shares together (`50/50`, `33/33/33`, ...), a mode picker for any
/// level count (equal risk, equal lots, heavier near or far from price), and
/// a per-level percentage editor for Custom.
class GridLotSplitSection extends StatelessWidget {
  const GridLotSplitSection({
    super.key,
    required this.split,
    required this.levels,
    required this.onModeChanged,
    required this.onPreset,
    required this.onCustomChanged,
    this.generation = 0,
    this.showHeader = true,
  });

  final GridLotSplit split;

  /// False when an enclosing widget (e.g. a collapsible section) already
  /// renders its own "Lot split" title, so this doesn't repeat it.
  final bool showHeader;

  /// Bumped by the form whenever the split is replaced wholesale (a preset,
  /// a mode switch) so the Custom fields re-seed from the new shares instead
  /// of keeping what was typed before. Not bumped per keystroke, which would
  /// steal focus mid-edit.
  final int generation;

  /// The form's current Grid Levels, or null while the field is invalid.
  final int? levels;

  final ValueChanged<GridLotSplitMode> onModeChanged;
  final ValueChanged<GridLotSplitPreset> onPreset;
  final ValueChanged<List<double>> onCustomChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final levelCount = levels;
    final percents = levelCount == null ? const <double>[] : split.percentsFor(levelCount);
    final error = levelCount == null ? null : split.validate(levelCount);

    return Container(
      padding: showHeader ? const EdgeInsets.all(AppSpacing.md) : EdgeInsets.zero,
      decoration: showHeader
          ? BoxDecoration(
              color: tokens.surfaceRaised,
              borderRadius: context.shape.chipRadius,
              border: Border.all(color: tokens.border),
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showHeader) ...[
            Row(
              children: [
                Icon(Icons.stacked_bar_chart, size: 18, color: tokens.brand),
                const SizedBox(width: AppSpacing.sm),
                Expanded(child: Text('Lot split', style: context.text.titleSmall)),
                const FeatureInfoIcon(
                  title: 'Lot split',
                  explanation:
                      'Decides how the grid\'s lots are shared across its levels. It never changes how much '
                      'you risk: whatever the split, the whole grid stopping out at the Outer SL costs exactly '
                      'your Total Risk %. Shares are listed nearest to price first.\n\n'
                      'Equal risk (the default) gives every level the same money at risk, so levels closer to '
                      'the stop carry more lots. Equal lots gives every level the same size.',
                  example:
                      '3 levels, 33/33/33: three equal lots. 50/30/20: half the size on the level that '
                      'fills first, a fifth on the deepest one.',
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
          ],
          Text('Quick load', style: context.text.labelMedium),
          const SizedBox(height: AppSpacing.xs),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            children: [
              for (final preset in kGridLotSplitPresets)
                ActionChip(
                  key: ValueKey('lot-split-preset-${preset.label}'),
                  label: Text(preset.label),
                  onPressed: () => onPreset(preset),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Text('Mode', style: context.text.labelMedium),
          const SizedBox(height: AppSpacing.xs),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            children: [
              for (final mode in GridLotSplitMode.values)
                ChoiceChip(
                  key: ValueKey('lot-split-mode-${mode.id}'),
                  label: Text(mode.label),
                  selected: split.mode == mode,
                  onSelected: (_) => onModeChanged(mode),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(split.mode.description, style: context.text.bodySmall),
          if (split.mode == GridLotSplitMode.custom && levelCount != null && levelCount >= 2) ...[
            const SizedBox(height: AppSpacing.md),
            _CustomSplitEditor(
              key: ValueKey('lot-split-editor-$generation-$levelCount'),
              percents: split.customPercents,
              levels: levelCount,
              onChanged: onCustomChanged,
            ),
          ],
          if (percents.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.md),
            _SplitBar(percents: percents),
            const SizedBox(height: AppSpacing.xs),
            Text(
              levelCount != null && levelCount <= 12
                  ? 'Nearest price → farthest: ${formatLotSplit(percents)} %'
                  : 'Nearest price → farthest, ${percents.length} levels',
              style: context.text.labelSmall,
            ),
          ],
          if (error != null) ...[
            const SizedBox(height: AppSpacing.sm),
            Text(error, style: context.text.bodySmall?.copyWith(color: tokens.negative)),
          ],
        ],
      ),
    );
  }
}

/// A single horizontal bar split into one segment per level, widths
/// proportional to each level's share -- the split at a glance.
class _SplitBar extends StatelessWidget {
  const _SplitBar({required this.percents});

  final List<double> percents;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return ClipRRect(
      borderRadius: AppRadius.pillShape,
      child: SizedBox(
        height: 10,
        child: Row(
          children: [
            for (var i = 0; i < percents.length; i++)
              Expanded(
                // flex needs an int; x100 keeps one decimal of precision.
                flex: math.max(1, (percents[i] * 100).round()),
                child: Container(
                  margin: EdgeInsets.only(right: i == percents.length - 1 ? 0 : 1),
                  // Nearest level brightest, fading outward.
                  color: tokens.brand.withValues(alpha: 1 - (i / percents.length) * 0.65),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// One percentage field per level for the Custom split. Shares need not sum
/// to exactly 100 -- they are relative -- but the running total is shown so
/// a typo is obvious.
class _CustomSplitEditor extends StatelessWidget {
  const _CustomSplitEditor({super.key, required this.percents, required this.levels, required this.onChanged});

  final List<double> percents;
  final int levels;
  final ValueChanged<List<double>> onChanged;

  /// Kept far below the 500-level ceiling: past this a per-level editor is
  /// no longer usable on a phone, and a ramp mode says the same thing.
  static const maxEditableLevels = 12;

  @override
  Widget build(BuildContext context) {
    if (levels > maxEditableLevels) {
      return Text(
        'Custom shares can be edited for up to $maxEditableLevels levels. For a longer ladder use '
        'Equal lots or a More near/far ramp.',
        style: context.text.bodySmall?.copyWith(color: context.tokens.negative),
      );
    }
    final total = percents.fold<double>(0, (sum, p) => sum + p);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: [
            for (var i = 0; i < levels; i++)
              SizedBox(
                width: 84,
                child: TextFormField(
                  key: ValueKey('lot-split-custom-$i'),
                  initialValue: i < percents.length ? _fmt(percents[i]) : '',
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  inputFormatters: decimalInputFormatters,
                  decoration: InputDecoration(labelText: 'L${i + 1} %', isDense: true),
                  onChanged: (value) {
                    final next = List<double>.generate(levels, (k) => k < percents.length ? percents[k] : 0);
                    next[i] = double.tryParse(value.trim()) ?? 0;
                    onChanged(next);
                  },
                ),
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          'L1 is nearest price. Total ${_fmt(total)} (shares are relative, so it need not be exactly 100).',
          style: context.text.labelSmall,
        ),
      ],
    );
  }

  static String _fmt(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2);
}
