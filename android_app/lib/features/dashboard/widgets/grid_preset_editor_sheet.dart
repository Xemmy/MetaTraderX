import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/grid_preset_config.dart';
import '../../../core/models/symbol_category.dart';
import '../../../core/settings/grid_preset_repository.dart';
import '../../../core/utils/input_formatters.dart';

/// Lets the trader edit the Scalp Grid preset's shape per [SymbolCategory]
/// (Crypto, Metals & Energy, FX Majors, ...) instead of the app carrying one
/// fixed shape for every symbol -- see [ScalpGridPresetConfig]'s header
/// comment for why that matters (BTC's per-lot dollar volatility can bank a
/// gold-tuned Grid Cycle in minutes).
///
/// Opened from the Grid form via [showGridPresetEditor]; [initialCategory]
/// starts the sheet on whichever category the typed symbol falls into.
Future<void> showGridPresetEditor(BuildContext context, {required SymbolCategory initialCategory}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _GridPresetEditorSheet(initialCategory: initialCategory),
  );
}

class _GridPresetEditorSheet extends ConsumerStatefulWidget {
  const _GridPresetEditorSheet({required this.initialCategory});

  final SymbolCategory initialCategory;

  @override
  ConsumerState<_GridPresetEditorSheet> createState() => _GridPresetEditorSheetState();
}

class _GridPresetEditorSheetState extends ConsumerState<_GridPresetEditorSheet> {
  late SymbolCategory _category =
      widget.initialCategory == SymbolCategory.all ? SymbolCategory.fxMajors : widget.initialCategory;

  late final _stepController = TextEditingController();
  late final _slController = TextEditingController();
  late final _levelsController = TextEditingController();
  late final _tpController = TextEditingController();
  late final _armController = TextEditingController();
  late final _giveBackController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadFields();
  }

  @override
  void dispose() {
    _stepController.dispose();
    _slController.dispose();
    _levelsController.dispose();
    _tpController.dispose();
    _armController.dispose();
    _giveBackController.dispose();
    super.dispose();
  }

  void _loadFields() {
    final config = ref.read(gridPresetSettingsProvider).book.forCategory(_category);
    _stepController.text = config.stepAtrMultiplier.toString();
    _slController.text = config.slAtrMultiplier.toString();
    _levelsController.text = config.gridLevels.toString();
    _tpController.text = config.tpPercent.toString();
    _armController.text = config.trailArmPercent.toString();
    _giveBackController.text = config.trailGiveBackPercent.toString();
  }

  void _save() {
    final config = ScalpGridPresetConfig(
      stepAtrMultiplier: double.tryParse(_stepController.text.trim()) ?? ScalpGridPresetConfig.defaultConfig.stepAtrMultiplier,
      slAtrMultiplier: double.tryParse(_slController.text.trim()) ?? ScalpGridPresetConfig.defaultConfig.slAtrMultiplier,
      gridLevels: int.tryParse(_levelsController.text.trim()) ?? ScalpGridPresetConfig.defaultConfig.gridLevels,
      tpPercent: double.tryParse(_tpController.text.trim()) ?? ScalpGridPresetConfig.defaultConfig.tpPercent,
      trailArmPercent: double.tryParse(_armController.text.trim()) ?? ScalpGridPresetConfig.defaultConfig.trailArmPercent,
      trailGiveBackPercent:
          double.tryParse(_giveBackController.text.trim()) ?? ScalpGridPresetConfig.defaultConfig.trailGiveBackPercent,
    );
    ref.read(gridPresetSettingsProvider.notifier).savePreset(_category, config);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final categories = SymbolCategory.values.where((c) => c != SymbolCategory.all).toList();
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          left: 16,
          right: 16,
          top: 16,
          bottom: 16 + MediaQuery.of(context).viewInsets.bottom,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Scalp Grid preset', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 4),
              Text(
                'Sets the shape the "Scalp Grid preset" button fills in for symbols in this category.',
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: Theme.of(context).colorScheme.outline),
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<SymbolCategory>(
                initialValue: _category,
                decoration: const InputDecoration(labelText: 'Category'),
                items: [
                  for (final category in categories) DropdownMenuItem(value: category, child: Text(category.label)),
                ],
                onChanged: (category) {
                  if (category == null) return;
                  setState(() {
                    _category = category;
                    _loadFields();
                  });
                },
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: TextFormField(
                      controller: _stepController,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: decimalInputFormatters,
                      decoration: const InputDecoration(labelText: 'Step (x ATR)'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextFormField(
                      controller: _slController,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: decimalInputFormatters,
                      decoration: const InputDecoration(labelText: 'Outer SL (x ATR)'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _levelsController,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Grid Levels'),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextFormField(
                      controller: _tpController,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: decimalInputFormatters,
                      decoration: const InputDecoration(labelText: 'Cycle Target %'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextFormField(
                      controller: _armController,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: decimalInputFormatters,
                      decoration: const InputDecoration(labelText: 'Trail Arm %'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _giveBackController,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: decimalInputFormatters,
                decoration: const InputDecoration(labelText: 'Trail Give-back %'),
              ),
              const SizedBox(height: 20),
              Row(
                children: [
                  TextButton(
                    onPressed: () {
                      ref.read(gridPresetSettingsProvider.notifier).resetToDefault(_category);
                      setState(_loadFields);
                    },
                    child: const Text('Reset to default'),
                  ),
                  const Spacer(),
                  FilledButton(onPressed: _save, child: const Text('Save')),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
