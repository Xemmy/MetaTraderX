import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/models/execute_order.dart';
import '../../../../widgets/risk_preview_widget.dart';
import '../../../dashboard/providers/dashboard_providers.dart';
import '../../../dashboard/state/dashboard_state.dart';

/// Bottom sheet for the group header's Scale In button: fixed
/// symbol/direction (mirrored from the group), editable lots + Stop Loss.
/// SL is required -- EXECUTE_ORDER (bridge and EA both) rejects SL-less
/// orders, so there is no point offering the option here.
class ScaleInSheet extends ConsumerStatefulWidget {
  const ScaleInSheet({super.key, required this.symbol, required this.side, this.initialVolume, this.initialStopLoss});

  final String symbol;
  final OrderSide side;
  final double? initialVolume;
  final double? initialStopLoss;

  @override
  ConsumerState<ScaleInSheet> createState() => _ScaleInSheetState();
}

class _ScaleInSheetState extends ConsumerState<ScaleInSheet> {
  late final TextEditingController _volumeController = TextEditingController(
    text: widget.initialVolume?.toString() ?? '',
  );
  late final TextEditingController _slController = TextEditingController(
    text: widget.initialStopLoss?.toString() ?? '',
  );
  String? _error;

  @override
  void initState() {
    super.initState();
    // Drives the Cumulative Risk Preview's real-time recompute as the
    // trader types, same pattern as the Execution tab's Order Summary card.
    _volumeController.addListener(() => setState(() {}));
    _slController.addListener(() => setState(() {}));
    // Multi-Symbol Price Streaming: this group's symbol may not be the EA's
    // own attached chart symbol, so ask it to also stream live TICK/
    // SYMBOL_INFO for it -- otherwise [_newRiskUsd] has no price to work
    // from. Added to the shared watch set (see DashboardNotifier.watchSymbol)
    // rather than sent alone, so this doesn't clobber whatever the Execution
    // tab is already watching. Fire-and-forget: this sheet already shows its
    // own "no live price" fallback if the request never lands.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(dashboardProvider.notifier).watchSymbol(widget.symbol);
    });
  }

  @override
  void dispose() {
    _volumeController.dispose();
    _slController.dispose();
    // Stop watching once this sheet closes -- the Execution tab (or another
    // still-open sheet) keeps its own symbol watched independently, since
    // the set is shared and additive.
    ref.read(dashboardProvider.notifier).unwatchSymbol(widget.symbol);
    super.dispose();
  }

  /// This scale-in's own projected dollar risk: entry-to-stop price
  /// distance (entry approximated by the live ask/bid for the group's
  /// side, since this submits as a market order) converted to USD the same
  /// stopLossPoints*tickValue convention used everywhere else in the app
  /// (see RiskCalculator.calculateLotSize). Null when there's no live tick
  /// or symbol specs yet for this symbol -- the preview just shows $0 new
  /// risk in that case, same as an unset field.
  double? _newRiskUsd(DashboardState state) {
    final symbolInfo = state.symbolInfoForSymbol(widget.symbol);
    final tick = state.tickForSymbol(widget.symbol);
    if (symbolInfo == null || tick == null) return null;
    final volume = double.tryParse(_volumeController.text.trim());
    final stopLoss = double.tryParse(_slController.text.trim());
    if (volume == null || volume <= 0 || stopLoss == null || stopLoss <= 0) return null;
    final entry = widget.side == OrderSide.buy ? tick.ask : tick.bid;
    final distancePoints = (entry - stopLoss).abs() / symbolInfo.pipSize;
    return distancePoints * symbolInfo.tickValue * volume;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = ref.watch(dashboardProvider);
    final exposure = state.exposureForSymbol(widget.symbol);
    final volume = double.tryParse(_volumeController.text.trim()) ?? 0;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(left: 20, right: 20, top: 20, bottom: 20 + MediaQuery.of(context).viewInsets.bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Scale In · ${widget.symbol} ${widget.side.wireValue}', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              'Adds a market order in the same direction as this group. Lots and stop loss are '
              'prefilled from the group\'s smallest leg and current stop.',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _volumeController,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Volume (lots)', isDense: true),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _slController,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(labelText: 'Stop loss (price, required)', isDense: true),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(_error!, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error)),
            ],
            const SizedBox(height: 16),
            CumulativeRiskPreview(
              openLots: exposure?.openLots ?? 0,
              pendingLots: exposure?.pendingLots ?? 0,
              newLots: volume,
              activeRiskUsd: exposure?.activeRiskUsd ?? 0,
              newRiskUsd: _newRiskUsd(state) ?? 0,
              currency: state.currency,
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
                const SizedBox(width: 8),
                FilledButton(onPressed: _submit, child: const Text('Review')),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _submit() {
    final volume = double.tryParse(_volumeController.text.trim());
    if (volume == null || volume <= 0) {
      setState(() => _error = 'Volume must be a positive lot size');
      return;
    }
    final stopLoss = double.tryParse(_slController.text.trim());
    if (stopLoss == null || stopLoss <= 0) {
      setState(() => _error = 'Stop loss is required and must be a positive price');
      return;
    }
    Navigator.of(context).pop((volume: volume, stopLoss: stopLoss));
  }
}
