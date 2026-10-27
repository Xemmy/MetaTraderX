import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/settings/range_extend_presets_repository.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/utils/input_formatters.dart';

/// Bottom sheet for editing the Grid form's range-extension chip widths.
/// Saved values apply at once and survive restarts.
Future<void> showRangeExtendPresetsEditor(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => const RangeExtendPresetsEditor(),
  );
}

class RangeExtendPresetsEditor extends ConsumerStatefulWidget {
  const RangeExtendPresetsEditor({super.key});

  @override
  ConsumerState<RangeExtendPresetsEditor> createState() => _RangeExtendPresetsEditorState();
}

class _RangeExtendPresetsEditorState extends ConsumerState<RangeExtendPresetsEditor> {
  final List<TextEditingController> _controllers = [];
  String? _error;

  static String _format(double v) => v % 1 == 0 ? v.toStringAsFixed(0) : v.toString();

  @override
  void initState() {
    super.initState();
    _fill(ref.read(rangeExtendPresetsProvider));
  }

  void _fill(List<double> values) {
    for (final c in _controllers) {
      c.dispose();
    }
    _controllers
      ..clear()
      ..addAll([for (final v in values) TextEditingController(text: _format(v))]);
  }

  @override
  void dispose() {
    for (final c in _controllers) {
      c.dispose();
    }
    super.dispose();
  }

  void _save() {
    final values = <double>[];
    for (final c in _controllers) {
      final text = c.text.trim();
      if (text.isEmpty) continue;
      final parsed = double.tryParse(text);
      if (parsed == null ||
          parsed < RangeExtendPresetsRepository.minPips ||
          parsed > RangeExtendPresetsRepository.maxPips) {
        setState(() => _error =
            'Each width must be between ${RangeExtendPresetsRepository.minPips.toStringAsFixed(0)} and '
            '${RangeExtendPresetsRepository.maxPips.toStringAsFixed(0)} pips.');
        return;
      }
      values.add(parsed);
    }
    if (values.isEmpty) {
      setState(() => _error = 'Keep at least one width, or use Reset to defaults.');
      return;
    }
    ref.read(rangeExtendPresetsProvider.notifier).set(values);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        AppSpacing.lg,
        0,
        AppSpacing.lg,
        AppSpacing.xl + MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Range extension widths', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 4),
            Text(
              'Pips from the current price for the quick-set chips. Up to ${RangeExtendPresetsRepository.maxCount}; blank rows are dropped.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            AppSpacing.gapMd,
            for (var i = 0; i < _controllers.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: ValueKey('range-preset-field-$i'),
                        controller: _controllers[i],
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        inputFormatters: decimalInputFormatters,
                        decoration: const InputDecoration(labelText: 'Pips', suffixText: 'pips'),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Remove',
                      icon: const Icon(Icons.remove_circle_outline),
                      onPressed: () => setState(() => _controllers.removeAt(i).dispose()),
                    ),
                  ],
                ),
              ),
            if (_controllers.length < RangeExtendPresetsRepository.maxCount)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: const ValueKey('range-preset-add'),
                  icon: const Icon(Icons.add),
                  label: const Text('Add width'),
                  onPressed: () => setState(() => _controllers.add(TextEditingController())),
                ),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.sm),
                child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
            AppSpacing.gapMd,
            Row(
              children: [
                TextButton(
                  key: const ValueKey('range-preset-reset'),
                  onPressed: () => setState(() {
                    _error = null;
                    _fill(RangeExtendPresetsRepository.defaults);
                  }),
                  child: const Text('Reset to defaults'),
                ),
                const Spacer(),
                FilledButton(
                  key: const ValueKey('range-preset-save'),
                  onPressed: _save,
                  child: const Text('Save'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
