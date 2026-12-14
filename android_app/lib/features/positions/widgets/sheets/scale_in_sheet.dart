import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/models/execute_order.dart';
import '../../../../core/utils/input_formatters.dart';
import '../../../../core/utils/order_validation.dart';
import '../../../../core/utils/risk_calculator.dart';
import '../../../../widgets/risk_preview_widget.dart';
import '../../../dashboard/providers/dashboard_providers.dart';
import '../../../dashboard/state/dashboard_notifier.dart';
import '../../../dashboard/state/dashboard_state.dart';
import 'edit_sheet_row.dart';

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
    // Captured now: Riverpod refuses `ref` inside dispose(), so reading the
    // notifier there threw every time the sheet closed.
    _dashboard = ref.read(dashboardProvider.notifier);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _dashboard.watchSymbol(widget.symbol);
    });
  }

  late final DashboardNotifier _dashboard;

  @override
  void dispose() {
    _volumeController.dispose();
    _slController.dispose();
    // Stop watching once this sheet closes -- the Execution tab (or another
    // still-open sheet) keeps its own symbol watched independently, since
    // the set is shared and additive.
    _dashboard.unwatchSymbol(widget.symbol);
    super.dispose();
  }

  static double? _parse(String text) => double.tryParse(text.trim().replaceAll(',', '.'));

  /// This scale-in's own projected loss at the stop, in account currency:
  /// entry-to-stop price distance (entry approximated by the live ask/bid
  /// for the group's side, since this submits as a market order) through
  /// [RiskCalculator.moneyAtStop] -- the EA's own (distance / tickSize) *
  /// tickValue formula. Dividing by the pip size, as this used to, showed
  /// about a tenth of the real loss on 3/5-digit symbols. Null when there's
  /// no live tick or symbol specs yet for this symbol.
  double? _newRiskUsd(DashboardState state) {
    final symbolInfo = state.symbolInfoForSymbol(widget.symbol);
    final tick = state.tickForSymbol(widget.symbol);
    if (symbolInfo == null || tick == null) return null;
    final volume = _parse(_volumeController.text);
    final stopLoss = _parse(_slController.text);
    if (volume == null || volume <= 0 || stopLoss == null || stopLoss <= 0) return null;
    final entry = widget.side == OrderSide.buy ? tick.ask : tick.bid;
    if (symbolInfo.tickSize <= 0 && symbolInfo.point <= 0) return null;
    return RiskCalculator.moneyAtStop(
      lots: volume,
      distance: entry - stopLoss,
      tickSize: symbolInfo.tickSize,
      tickValue: symbolInfo.tickValue,
      point: symbolInfo.point,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = ref.watch(dashboardProvider);
    final exposure = state.exposureForSymbol(widget.symbol);
    final volume = _parse(_volumeController.text) ?? 0;
    return SafeArea(
      child: Padding(
        padding: editSheetPadding(context),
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
              inputFormatters: decimalInputFormatters,
              decoration: const InputDecoration(labelText: 'Volume (lots)', isDense: true),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _slController,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: decimalInputFormatters,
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
    final volume = _parse(_volumeController.text);
    if (volume == null || volume <= 0) {
      setState(() => _error = 'Volume must be a positive lot size');
      return;
    }
    final stopLoss = _parse(_slController.text);
    if (stopLoss == null || stopLoss <= 0) {
      setState(() => _error = 'Stop loss is required and must be a positive price');
      return;
    }
    // This is a market order: the stop must be on the losing side of the
    // live price. Without a price the side cannot be checked, so wait for
    // one instead of skipping the check.
    final tick = ref.read(dashboardProvider).tickForSymbol(widget.symbol);
    if (tick == null) {
      setState(() => _error = 'Waiting for a live ${widget.symbol} price to check the stop loss');
      return;
    }
    final sideError = validateStopLossPrice(side: widget.side, stopLossPrice: stopLoss, bid: tick.bid, ask: tick.ask);
    if (sideError != null) {
      setState(() => _error = sideError);
      return;
    }
    Navigator.of(context).pop((volume: volume, stopLoss: stopLoss));
  }
}
