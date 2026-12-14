import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/models/basket_status.dart';
import '../../../../core/models/execute_order.dart';
import '../../../../core/models/modify_grid.dart';
import '../../../../core/utils/grid_calculator.dart';
import '../../../../core/utils/grid_modify_calculator.dart';
import '../../../../core/utils/price_format.dart';
import '../../../../widgets/risk_preview_widget.dart';
import '../../../dashboard/providers/dashboard_providers.dart';
import '../../../dashboard/state/dashboard_notifier.dart';
import 'edit_sheet_row.dart';
import '../../../../core/utils/input_formatters.dart';

/// What [ModifyGridSheet] hands back: the payload to send, plus the
/// sentence the confirm dialog shows. The text is built in the sheet
/// because that is where the live projection lives.
/// A price or price distance as an editable string: six decimals (enough for
/// any FX/metal/index quote -- the EA re-normalizes to the symbol's digits)
/// with trailing zeros dropped, so 1.1935 reads as 1.1935, not 1.194.
String _fmt(double value) => trimDecimals(value, 6);

typedef ModifyGridResult = ({ModifyGridPayload payload, String confirmationText});

/// Bottom sheet for Grid Controls' "Edit grid": the shared outer stop, the
/// TP1/TP2/TP3 bucket prices, the spacing between resting legs, and the size
/// of each resting leg.
///
/// Deliberately not [ModifySlTpSheet]. That sheet's Price/Pips model
/// assumes a per-position entry to measure a distance from, and its
/// "apply to all positions on this symbol" scope is account-shaped rather
/// than grid-shaped -- neither maps onto a ladder with one shared stop and
/// three price buckets.
///
/// The projection is the point of the sheet. A grid's outer stop is carried
/// by every leg, so moving it re-prices the legs that have already filled
/// as well as the ones still resting -- the risk row shows both, because
/// "I'm only moving the stop on the orders that haven't triggered" is the
/// natural and wrong reading of what this does.
class ModifyGridSheet extends ConsumerStatefulWidget {
  const ModifyGridSheet({
    super.key,
    required this.orderId,
    required this.symbol,
    required this.positions,
    required this.restingLegs,
    required this.currentOuterSl,
  });

  final String orderId;
  final String symbol;
  final List<BasketPosition> positions;
  final List<PendingOrder> restingLegs;
  final double? currentOuterSl;

  @override
  ConsumerState<ModifyGridSheet> createState() => _ModifyGridSheetState();
}

class _ModifyGridSheetState extends ConsumerState<ModifyGridSheet> {
  late final TextEditingController _slController = TextEditingController(
    text: widget.currentOuterSl?.toString() ?? '',
  );
  final TextEditingController _tp1Controller = TextEditingController();
  final TextEditingController _tp2Controller = TextEditingController();
  final TextEditingController _tp3Controller = TextEditingController();

  /// One volume field per resting leg, keyed by that leg's ticket and
  /// prefilled with its current size. A field left at its prefill sends no
  /// override, so an untouched sheet resizes nothing.
  late final Map<int, TextEditingController> _volumeControllers = {
    for (final leg in widget.restingLegs) leg.ticket: TextEditingController(text: leg.volume.toString()),
  };

  /// One entry-price field per resting leg, prefilled with its current
  /// price. The spacing control below rewrites these; they can also be
  /// edited one by one for an uneven ladder.
  late final Map<int, TextEditingController> _priceControllers = {
    for (final leg in widget.restingLegs) leg.ticket: TextEditingController(text: _fmt(leg.price)),
  };

  /// Distance between neighbouring resting legs. Prefilled with the ladder's
  /// current average step so "widen by 25%" starts from what is on the book.
  late final TextEditingController _spacingController = TextEditingController(
    text: _currentStep() == null ? '' : _fmt(_currentStep()!),
  );

  String? _error;

  /// Captured in [initState] rather than read in [dispose]: `ref` is not
  /// usable once this element is unmounted, and a bottom sheet can be torn
  /// down together with the tree above it (which is exactly what happens
  /// when a test ends with the sheet still open).
  DashboardNotifier? _notifier;

  @override
  void initState() {
    super.initState();
    // Live-recompute the projection as the trader types, same pattern the
    // Scale In sheet uses.
    _slController.addListener(() => setState(() {}));
    for (final controller in _volumeControllers.values) {
      controller.addListener(() => setState(() {}));
    }
    for (final controller in _priceControllers.values) {
      controller.addListener(() => setState(() {}));
    }
    // The grid's symbol may not be the EA's attached chart symbol, so ask it
    // to stream SYMBOL_INFO for it -- without tick specs there is no USD
    // conversion and the projection can only show lots.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _notifier = ref.read(dashboardProvider.notifier);
      _notifier!.watchSymbol(widget.symbol);
    });
  }

  @override
  void dispose() {
    _slController.dispose();
    _tp1Controller.dispose();
    _tp2Controller.dispose();
    _tp3Controller.dispose();
    for (final controller in _volumeControllers.values) {
      controller.dispose();
    }
    for (final controller in _priceControllers.values) {
      controller.dispose();
    }
    _spacingController.dispose();
    _notifier?.unwatchSymbol(widget.symbol);
    super.dispose();
  }

  /// A grid deploys on one side, so any leg's direction is the ladder's.
  OrderSide? get _direction {
    for (final position in widget.positions) {
      if (position.direction != null) return position.direction;
    }
    for (final leg in widget.restingLegs) {
      if (leg.direction != null) return leg.direction;
    }
    return null;
  }

  /// Every leg of this grid at its post-edit volume -- filled ones at their
  /// real entry, resting ones at the price they would fill.
  List<GridLegRisk> _legs() {
    return [
      for (final position in widget.positions)
        if (position.openPrice != null && position.volume != null)
          GridLegRisk(isOpen: true, entryPrice: position.openPrice!, volume: position.volume!),
      for (final leg in widget.restingLegs)
        GridLegRisk(isOpen: false, entryPrice: _priceFor(leg), volume: _volumeFor(leg)),
    ];
  }

  double _priceFor(PendingOrder leg) =>
      double.tryParse(_priceControllers[leg.ticket]?.text.trim() ?? '') ?? leg.price;

  /// Resting legs ordered from the one nearest the market outward -- the
  /// highest BUY limit first, the lowest SELL limit first. The nearest leg is
  /// the spacing anchor: it stays put and the rest fan out behind it.
  List<PendingOrder> _legsNearestFirst() {
    final legs = [...widget.restingLegs];
    final sell = _direction == OrderSide.sell;
    legs.sort((a, b) => sell ? a.price.compareTo(b.price) : b.price.compareTo(a.price));
    return legs;
  }

  /// Average gap between neighbouring resting legs, or null with fewer than two.
  double? _currentStep() {
    final legs = _legsNearestFirst();
    if (legs.length < 2) return null;
    return (legs.first.price - legs.last.price).abs() / (legs.length - 1);
  }

  /// Rewrites every resting leg's price field so they sit [step] apart,
  /// anchored on the leg nearest the market.
  void _applySpacing(double step) {
    final legs = _legsNearestFirst();
    if (legs.length < 2 || step <= 0) return;
    final sign = _direction == OrderSide.sell ? 1 : -1;
    final anchor = legs.first.price;
    setState(() {
      _spacingController.text = _fmt(step);
      for (var i = 0; i < legs.length; i++) {
        _priceControllers[legs[i].ticket]?.text = _fmt(anchor + sign * step * i);
      }
      _error = null;
    });
  }

  void _scaleSpacing(double factor) {
    final step = double.tryParse(_spacingController.text.trim()) ?? _currentStep();
    if (step == null) return;
    _applySpacing(step * factor);
  }

  double _volumeFor(PendingOrder leg) =>
      double.tryParse(_volumeControllers[leg.ticket]?.text.trim() ?? '') ?? leg.volume;

  /// The ladder's price span, which is what a shared stop has to clear.
  ({double lo, double hi})? _ladderBounds() {
    final prices = <double>[
      for (final position in widget.positions)
        if (position.openPrice != null) position.openPrice!,
      for (final leg in widget.restingLegs) _priceFor(leg),
    ];
    if (prices.isEmpty) return null;
    var lo = prices.first;
    var hi = prices.first;
    for (final price in prices) {
      if (price < lo) lo = price;
      if (price > hi) hi = price;
    }
    return (lo: lo, hi: hi);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = ref.watch(dashboardProvider);
    final symbolInfo = state.symbolInfoForSymbol(widget.symbol);
    final newSl = double.tryParse(_slController.text.trim());

    final projection = (symbolInfo != null && newSl != null)
        ? projectGridRiskForNewStop(
            legs: _legs(),
            currentOuterSl: widget.currentOuterSl,
            newOuterSl: newSl,
            tickValue: symbolInfo.tickValue,
            tickSize: symbolInfo.tickSize,
            accountBalance: state.balance,
          )
        : GridModifyProjection.zero;
    final hasProjection = projection.projectedRiskUsd > 0;

    return SafeArea(
      child: Padding(
        padding: editSheetPadding(context),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Edit grid · ${widget.symbol} · ${widget.orderId}', style: theme.textTheme.titleMedium),
              const SizedBox(height: 4),
              Text(
                _scopeDescription(),
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _slController,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: decimalInputFormatters,
                decoration: const InputDecoration(
                  labelText: 'Outer stop loss (price, shared by every leg)',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(child: _tpField(_tp1Controller, 'TP1')),
                  const SizedBox(width: 8),
                  Expanded(child: _tpField(_tp2Controller, 'TP2')),
                  const SizedBox(width: 8),
                  Expanded(child: _tpField(_tp3Controller, 'TP3')),
                ],
              ),
              if (widget.restingLegs.length >= 2) ...[
                const SizedBox(height: 16),
                Text('Spacing', style: theme.textTheme.labelMedium),
                const SizedBox(height: 4),
                Text(
                  'Distance between resting legs. The leg nearest the market stays put and the rest '
                  'move to match. Filled legs never move.',
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _spacingController,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        inputFormatters: decimalInputFormatters,
                        decoration: const InputDecoration(labelText: 'Step between legs', isDense: true),
                        onSubmitted: (text) {
                          final step = double.tryParse(text.trim());
                          if (step != null) _applySpacing(step);
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.tonal(
                      onPressed: () {
                        final step = double.tryParse(_spacingController.text.trim());
                        if (step != null) _applySpacing(step);
                      },
                      child: const Text('Set'),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final (label, factor) in const [
                      ('Tighter 25%', 0.75),
                      ('Tighter 10%', 0.9),
                      ('Wider 10%', 1.1),
                      ('Wider 25%', 1.25),
                    ])
                      ActionChip(label: Text(label), onPressed: () => _scaleSpacing(factor)),
                  ],
                ),
              ],
              if (widget.restingLegs.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text('Resting legs', style: theme.textTheme.labelMedium),
                const SizedBox(height: 4),
                Text(
                  'A new price moves the order in place. A new size cancels the leg and re-places it, so '
                  'it gets a new ticket. Leave a field as-is to keep it.',
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
                ),
                for (final leg in _legsNearestFirst())
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _priceControllers[leg.ticket],
                            keyboardType: const TextInputType.numberWithOptions(decimal: true),
                            inputFormatters: decimalInputFormatters,
                            // A leg with no decoded level can't be addressed
                            // by MODIFY_GRID, so neither field is editable.
                            enabled: leg.level != null,
                            decoration: InputDecoration(
                              labelText: leg.level != null ? '${leg.tranche} price' : '${leg.tranche} - not editable',
                              isDense: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        SizedBox(
                          width: 96,
                          child: TextField(
                            controller: _volumeControllers[leg.ticket],
                            keyboardType: const TextInputType.numberWithOptions(decimal: true),
                            inputFormatters: decimalInputFormatters,
                            enabled: leg.level != null,
                            decoration: const InputDecoration(labelText: 'Lots', isDense: true),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
              const SizedBox(height: 16),
              EditSheetRow(
                label: 'Legs affected',
                value: '${widget.positions.length} open · ${widget.restingLegs.length} resting',
              ),
              if (hasProjection) ...[
                EditSheetRow(label: 'Risk now', value: projection.currentRiskUsd.toStringAsFixed(2)),
                EditSheetRow(label: 'Risk after', value: projection.projectedRiskUsd.toStringAsFixed(2)),
                EditSheetRow(
                  label: '  of which already open',
                  value: projection.openLegRiskUsd.toStringAsFixed(2),
                ),
                if (projection.projectedRiskPercent != null)
                  EditSheetRow(
                    label: 'Risk after (% of balance)',
                    value: '${projection.projectedRiskPercent!.toStringAsFixed(2)}%',
                  ),
              ] else
                Text(
                  newSl == null
                      ? 'Enter a stop loss to see what it would cost.'
                      : 'No live specs for ${widget.symbol} yet -- risk preview unavailable.',
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
                ),
              if (hasProjection) ...[
                const SizedBox(height: 12),
                CumulativeRiskPreview(
                  openLots: _openLots(),
                  pendingLots: _pendingLots(),
                  // A stop move adds no volume; a resize's net change is
                  // already folded into the lot totals above.
                  newLots: 0,
                  activeRiskUsd: projection.currentRiskUsd,
                  newRiskUsd: projection.deltaUsd,
                  isDanger: projection.increasesRisk,
                  currency: state.currency,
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
                  FilledButton(onPressed: () => _submit(projection), child: const Text('Review')),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tpField(TextEditingController controller, String label) => TextField(
        controller: controller,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        inputFormatters: decimalInputFormatters,
        decoration: InputDecoration(labelText: label, hintText: 'blank = keep', isDense: true),
      );

  String _scopeDescription() {
    if (widget.positions.isEmpty) {
      return widget.restingLegs.isEmpty
          ? 'This grid has no orders yet. Changes apply when it activates.'
          : 'Applies to all ${widget.restingLegs.length} resting leg(s) in this grid.';
    }
    return 'The outer stop is shared, so it applies to this grid\'s '
        '${widget.positions.length} open leg(s) as well as its ${widget.restingLegs.length} resting one(s).';
  }

  double _openLots() {
    var total = 0.0;
    for (final position in widget.positions) {
      total += position.volume ?? 0;
    }
    return total;
  }

  double _pendingLots() {
    var total = 0.0;
    for (final leg in widget.restingLegs) {
      total += _volumeFor(leg);
    }
    return total;
  }

  void _submit(GridModifyProjection projection) {
    final slText = _slController.text.trim();
    double? outerSl;
    if (slText.isNotEmpty) {
      outerSl = double.tryParse(slText);
      if (outerSl == null || outerSl <= 0) {
        setState(() => _error = 'Outer stop loss must be a positive price');
        return;
      }
      // Same invariant the EA re-checks: one stop shared by the whole ladder
      // can only be valid on one side of it, so it must clear every leg, not
      // just the nearest.
      // Skipped when the stop itself is unchanged: then it's a moved LEG that
      // crossed it, and the per-leg check below names that leg instead.
      final bounds = _ladderBounds();
      final direction = _direction;
      final unchanged = widget.currentOuterSl != null && outerSl == widget.currentOuterSl;
      if (!unchanged && bounds != null && direction != null) {
        final problem = validateGridOuterStopLoss(
          direction: direction,
          outerStopLoss: outerSl,
          rangeStart: bounds.lo,
          rangeEnd: bounds.hi,
        );
        if (problem != null) {
          setState(() => _error = problem);
          return;
        }
      }
      // Unchanged from what the legs already carry -- send nothing rather
      // than making the EA sweep every order and position for a no-op.
      if (widget.currentOuterSl != null && outerSl == widget.currentOuterSl) {
        outerSl = null;
      }
    }

    final tps = <double?>[];
    for (final controller in [_tp1Controller, _tp2Controller, _tp3Controller]) {
      final text = controller.text.trim();
      if (text.isEmpty) {
        tps.add(null);
        continue;
      }
      final value = double.tryParse(text);
      // 0 is allowed and meaningful: it clears that bucket's take-profit.
      if (value == null || value < 0) {
        setState(() => _error = 'Take profit prices must be zero or more');
        return;
      }
      tps.add(value);
    }

    final legVolumes = <GridLegVolume>[];
    for (final leg in widget.restingLegs) {
      final level = leg.level;
      if (level == null) continue;
      final text = _volumeControllers[leg.ticket]?.text.trim() ?? '';
      if (text.isEmpty) continue;
      final value = double.tryParse(text);
      if (value == null || value <= 0) {
        setState(() => _error = 'Leg sizes must be positive lot sizes');
        return;
      }
      if (value == leg.volume) continue; // untouched
      legVolumes.add(GridLegVolume(level: level, volume: value));
    }

    // The stop every leg must stay beyond: the new one if edited, else current.
    final effectiveSl = outerSl ?? widget.currentOuterSl;
    final sell = _direction == OrderSide.sell;
    final legPrices = <GridLegPrice>[];
    for (final leg in widget.restingLegs) {
      final level = leg.level;
      if (level == null) continue;
      final text = _priceControllers[leg.ticket]?.text.trim() ?? '';
      if (text.isEmpty) continue;
      final value = double.tryParse(text);
      if (value == null || value <= 0) {
        setState(() => _error = 'Leg prices must be positive');
        return;
      }
      if (_fmt(value) == _fmt(leg.price)) {
        continue; // untouched
      }
      if (effectiveSl != null && (sell ? value >= effectiveSl : value <= effectiveSl)) {
        setState(() => _error = '${leg.tranche} at ${_fmt(value)} would be past the stop '
            '(${_fmt(effectiveSl)}) -- widen the stop first or tighten the spacing');
        return;
      }
      legPrices.add(GridLegPrice(level: level, price: value));
    }

    if (outerSl == null && tps.every((tp) => tp == null) && legVolumes.isEmpty && legPrices.isEmpty) {
      setState(() => _error = 'Nothing to change -- edit the stop, a take profit, the spacing or a leg');
      return;
    }

    final payload = ModifyGridPayload(
      orderId: widget.orderId,
      outerSL: outerSl,
      tp1: tps[0],
      tp2: tps[1],
      tp3: tps[2],
      legVolumes: legVolumes.isEmpty ? null : legVolumes,
      legPrices: legPrices.isEmpty ? null : legPrices,
    );
    Navigator.of(context).pop(
      (payload: payload, confirmationText: _confirmationText(outerSl, projection, legPrices.length)),
    );
  }

  String _confirmationText(double? outerSl, GridModifyProjection projection, int movedLegs) {
    final buffer = StringBuffer();
    if (outerSl != null && widget.positions.isNotEmpty) {
      final total = widget.positions.length + widget.restingLegs.length;
      buffer.write(
        'This grid has ${widget.positions.length} open leg(s) and ${widget.restingLegs.length} resting. '
        'Moving the shared stop to $outerSl changes the risk on all $total.',
      );
    } else if (outerSl != null) {
      buffer.write('Moves this grid\'s shared stop to $outerSl.');
    } else {
      buffer.write('Applies the requested changes to this grid.');
    }
    if (movedLegs > 0) {
      buffer.write(' Moves $movedLegs resting leg(s) to new prices; filled legs stay where they are.');
    }
    if (projection.projectedRiskUsd > 0) {
      buffer.write(
        ' Projected max loss ${projection.projectedRiskUsd.toStringAsFixed(2)} '
        '(currently ${projection.currentRiskUsd.toStringAsFixed(2)}).',
      );
    }
    if (widget.positions.isEmpty && widget.restingLegs.isEmpty) {
      buffer.write(' This grid has no orders yet, so the change takes effect when it activates.');
    }
    return buffer.toString();
  }
}
