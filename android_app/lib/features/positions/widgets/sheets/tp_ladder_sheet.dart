import 'package:flutter/material.dart';

import '../../../../core/models/execute_order.dart';
import '../../../../core/models/modify_sl_tp.dart';
import '../../../../core/models/tp_ladder.dart';
import 'edit_sheet_row.dart';
import '../../../../core/utils/input_formatters.dart';

/// Result of [TpLadderSheet]. An empty [levels] means "clear the armed
/// ladder for this side" -- the same "explicit off" shape
/// [TpLadderPayload]'s own doc comment describes.
typedef TpLadderResult = ({SlTpMode mode, List<TpLadderLevel> levels});

/// Editor for one side's Take-Profit Ladder -- up to [maxTpLadderLevels]
/// rows, each a price/pips distance plus the percent of remaining volume it
/// closes. Rows are TP1 (nearest entry) first, TP3 (furthest) last, the same
/// order the EA requires them strictly monotonic in.
///
/// [direction] decides which way "beyond the previous level" points (up for
/// BUY, down for SELL) so the in-sheet validation matches exactly what the
/// EA itself will check (HandleSetTpLadder in mt5_ea/BasketManager.mqh) --
/// this only saves the trader a round trip to find out; the EA's own
/// validation is the actual authority, since a hand-opened side's average
/// entry can move between the sheet opening and the command landing.
class TpLadderSheet extends StatefulWidget {
  const TpLadderSheet({
    super.key,
    required this.title,
    required this.direction,
    this.subtitle,
    this.infoRows,
    this.initialLevels = const [],
    this.showPipsFields = true,
  });

  final String title;
  final OrderSide direction;
  final String? subtitle;
  final List<Widget>? infoRows;

  /// Pre-fills rows from the currently-armed ladder, when re-opening the
  /// sheet on a side that already has one (see
  /// [TpLadderStatus.levels] -- callers pass only the unfired ones, a fired
  /// level has nothing left to edit).
  final List<TpLadderLevel> initialLevels;

  /// Same "Settings > Pips Fields" toggle [ModifySlTpSheet.showPipsFields]
  /// honours.
  final bool showPipsFields;

  @override
  State<TpLadderSheet> createState() => _TpLadderSheetState();
}

class _Row {
  _Row({double? value, double? percent})
      : valueController = TextEditingController(text: value?.toString() ?? ''),
        percentController = TextEditingController(text: percent?.toString() ?? '');

  final TextEditingController valueController;
  final TextEditingController percentController;

  void dispose() {
    valueController.dispose();
    percentController.dispose();
  }
}

class _TpLadderSheetState extends State<TpLadderSheet> {
  late final List<_Row> _rows = widget.initialLevels.isEmpty
      ? [_Row()]
      : widget.initialLevels.map((l) => _Row(value: l.price ?? l.pips, percent: l.percent)).toList();
  SlTpMode _mode = SlTpMode.price;
  String? _error;

  @override
  void dispose() {
    for (final row in _rows) {
      row.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pipsMode = _mode == SlTpMode.pips;
    final isBuy = widget.direction == OrderSide.buy;
    return SafeArea(
      child: Padding(
        padding: editSheetPadding(context),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.title, style: theme.textTheme.titleMedium),
            if (widget.subtitle != null) ...[
              const SizedBox(height: 4),
              Text(widget.subtitle!, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline)),
            ],
            if (widget.infoRows != null) ...[const SizedBox(height: 16), ...widget.infoRows!],
            const SizedBox(height: 8),
            Text(
              'Each level closes a percent of whatever volume remains when '
              'price ${isBuy ? 'rises' : 'falls'} to it. TP1 is nearest, '
              'TP$maxTpLadderLevels furthest -- an empty ladder clears '
              'whatever is armed.',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
            ),
            const SizedBox(height: 16),
            if (widget.showPipsFields) ...[
              SegmentedButton<SlTpMode>(
                segments: const [
                  ButtonSegment(value: SlTpMode.price, label: Text('Price')),
                  ButtonSegment(value: SlTpMode.pips, label: Text('Pips')),
                ],
                selected: {_mode},
                onSelectionChanged: (selection) => setState(() {
                  _mode = selection.first;
                  _error = null;
                }),
              ),
              const SizedBox(height: 12),
            ],
            for (var i = 0; i < _rows.length; i++) ...[
              if (i > 0) const SizedBox(height: 8),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 28,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 14),
                      child: Text('TP${i + 1}', style: theme.textTheme.bodySmall),
                    ),
                  ),
                  Expanded(
                    child: TextField(
                      controller: _rows[i].valueController,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: decimalInputFormatters,
                      decoration: InputDecoration(labelText: pipsMode ? 'Pips' : 'Price', isDense: true),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 90,
                    child: TextField(
                      controller: _rows[i].percentController,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: decimalInputFormatters,
                      decoration: const InputDecoration(labelText: '%', isDense: true),
                    ),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.close, size: 18),
                    tooltip: 'Remove level',
                    onPressed: () => setState(() => _rows.removeAt(i)..dispose()),
                  ),
                ],
              ),
            ],
            if (_rows.length < maxTpLadderLevels) ...[
              const SizedBox(height: 4),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('Add level'),
                  onPressed: () => setState(() => _rows.add(_Row())),
                ),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error)),
            ],
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _submit,
                  child: Text(_rows.isEmpty ? 'Clear ladder' : 'Apply'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _submit() {
    final pipsMode = _mode == SlTpMode.pips;
    final unit = pipsMode ? 'pips' : 'price';
    final isBuy = widget.direction == OrderSide.buy;

    if (_rows.isEmpty) {
      Navigator.of(context).pop((mode: _mode, levels: const <TpLadderLevel>[]));
      return;
    }

    final levels = <TpLadderLevel>[];
    double? previous; // strictly monotonic check is EA-side (it knows the live average entry); here
    // this only orders the rows relative to EACH OTHER, which the trader controls directly.
    for (var i = 0; i < _rows.length; i++) {
      final valueText = _rows[i].valueController.text.trim();
      final percentText = _rows[i].percentController.text.trim();
      if (valueText.isEmpty || percentText.isEmpty) {
        setState(() => _error = 'TP${i + 1} needs both a $unit and a percent');
        return;
      }
      final value = double.tryParse(valueText);
      if (value == null || value <= 0) {
        setState(() => _error = 'TP${i + 1} $unit must be a positive number');
        return;
      }
      final percent = double.tryParse(percentText);
      if (percent == null || percent <= 0 || percent > 100) {
        setState(() => _error = 'TP${i + 1} percent must be greater than 0 and at most 100');
        return;
      }
      // Price mode: each level must be further from wherever the previous
      // one sits, in the favourable direction -- same "strictly beyond the
      // previous rung" rule the EA enforces against the live average entry.
      // Pips mode is already a distance FROM entry, so instead each row's
      // pips must simply exceed the previous row's (both count away from
      // entry the same way regardless of side).
      if (previous != null) {
        final inOrder = pipsMode ? value > previous : (isBuy ? value > previous : value < previous);
        if (!inOrder) {
          setState(() => _error = 'TP${i + 1} must be further from entry than TP$i');
          return;
        }
      }
      previous = value;
      levels.add(
        TpLadderLevel(
          price: pipsMode ? null : value,
          pips: pipsMode ? value : null,
          percent: percent,
        ),
      );
    }

    Navigator.of(context).pop((mode: _mode, levels: levels));
  }
}
