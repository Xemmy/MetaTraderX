import 'package:flutter/material.dart';

import '../../../../core/models/modify_sl_tp.dart';

/// Result of [ModifySlTpSheet]: [sl]/[tp] mean a price under
/// [SlTpMode.price] or a pips distance under [SlTpMode.pips]; [applyToAll]
/// is only ever true when the sheet was built with `showApplyToAll: true`.
typedef ModifySlTpResult = ({double? sl, double? tp, SlTpMode mode, bool applyToAll});

/// Shared SL/TP editor bottom sheet for the single-ticket
/// ([ModifySlTpPayload.ticket]) and whole-group ([ModifySlTpPayload.orderId])
/// scopes. A [SegmentedButton] switches between [SlTpMode.price] (an
/// absolute price) and [SlTpMode.pips] (a distance from each targeted
/// position's own entry price) -- the input fields relabel and revalidate
/// for whichever is selected. When [showApplyToAll] is set, a
/// [SwitchListTile] lets the ticket scope batch the edit across every
/// position sharing this one's symbol. Note: leaving a field blank means
/// "leave that stop unchanged", not "clear it" -- MODIFY_SL_TP can't clear
/// an existing Stop Loss (CLAUDE.md: the EA never leaves a position
/// unprotected).
class ModifySlTpSheet extends StatefulWidget {
  const ModifySlTpSheet({
    super.key,
    required this.title,
    this.subtitle,
    this.initialSl,
    this.initialTp,
    this.infoRows,
    this.showApplyToAll = false,
    this.applyToAllLabel,
    this.showPipsFields = true,
  });

  final String title;
  final String? subtitle;
  final double? initialSl;
  final double? initialTp;
  final List<Widget>? infoRows;
  final bool showApplyToAll;
  final String? applyToAllLabel;

  /// When false the Price/Pips selector is hidden and the sheet works in
  /// absolute price only (Settings -> Pips Fields). `_mode` already defaults
  /// to [SlTpMode.price], so hiding the selector is enough -- nothing can
  /// move it off price. Unambiguous here because both scopes target
  /// positions on a single symbol, unlike the account-wide editor in Basket
  /// Control where one price across several symbols would be meaningless.
  final bool showPipsFields;

  @override
  State<ModifySlTpSheet> createState() => _ModifySlTpSheetState();
}

class _ModifySlTpSheetState extends State<ModifySlTpSheet> {
  late final TextEditingController _slController = TextEditingController(text: widget.initialSl?.toString() ?? '');
  late final TextEditingController _tpController = TextEditingController(text: widget.initialTp?.toString() ?? '');
  SlTpMode _mode = SlTpMode.price;
  bool _applyToAll = false;
  String? _error;

  @override
  void dispose() {
    _slController.dispose();
    _tpController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pipsMode = _mode == SlTpMode.pips;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(left: 20, right: 20, top: 20, bottom: 20 + MediaQuery.of(context).viewInsets.bottom),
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
            TextField(
              controller: _slController,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                labelText: pipsMode ? 'Stop loss (pips, blank = unchanged)' : 'Stop loss (price, blank = unchanged)',
                isDense: true,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _tpController,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                labelText: pipsMode
                    ? 'Take profit (pips, blank = unchanged)'
                    : 'Take profit (price, blank = unchanged)',
                isDense: true,
              ),
            ),
            if (widget.showApplyToAll) ...[
              const SizedBox(height: 8),
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                value: _applyToAll,
                onChanged: (value) => setState(() => _applyToAll = value),
                title: Text(widget.applyToAllLabel ?? 'Apply to all active positions'),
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
                FilledButton(onPressed: _submit, child: const Text('Apply')),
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
    final slText = _slController.text.trim();
    final tpText = _tpController.text.trim();
    if (slText.isEmpty && tpText.isEmpty) {
      setState(() => _error = 'Enter a stop loss and/or take profit');
      return;
    }
    double? sl;
    if (slText.isNotEmpty) {
      sl = double.tryParse(slText);
      if (sl == null || sl <= 0) {
        setState(() => _error = 'Stop loss $unit must be a positive number');
        return;
      }
    }
    double? tp;
    if (tpText.isNotEmpty) {
      tp = double.tryParse(tpText);
      if (tp == null || (pipsMode && tp <= 0) || (!pipsMode && tp < 0)) {
        setState(() => _error = 'Take profit $unit must be ${pipsMode ? 'a positive number' : 'zero or more'}');
        return;
      }
    }
    Navigator.of(context).pop((sl: sl, tp: tp, mode: _mode, applyToAll: _applyToAll));
  }
}
