import 'package:flutter/material.dart';

import '../../../core/utils/price_points_converter.dart';
import '../../../core/utils/input_formatters.dart';

enum _LastEdited { none, price, pips }

/// Bidirectional Price <-> Pips calculator: editing either field updates
/// the other against [referencePrice], formatting the price to [digits]
/// decimal places so it reads correctly for both 3-decimal (JPY-style) and
/// 5-decimal (majors) pairs -- or any other digit count a broker uses.
/// [pipSize] is the broker-normalized price size of 1 pip (see
/// SymbolInfo.pipSize), not the raw platform point -- so "50" here always
/// means the same real-world distance regardless of the broker's digit
/// count.
///
/// When [referencePrice] itself moves (a new tick), whichever field the
/// trader *didn't* just edit is recomputed from the one they did -- so
/// typing a target price doesn't get silently rewritten by the next tick,
/// but a pips distance stays correct as the market moves.
class PricePointsCalculator extends StatefulWidget {
  const PricePointsCalculator({
    super.key,
    required this.referencePrice,
    required this.pipSize,
    required this.digits,
    this.referenceLabel = 'Reference price',
  });

  final double referencePrice;
  final double pipSize;
  final int digits;
  final String referenceLabel;

  @override
  State<PricePointsCalculator> createState() => _PricePointsCalculatorState();
}

class _PricePointsCalculatorState extends State<PricePointsCalculator> {
  final _priceController = TextEditingController();
  final _pipsController = TextEditingController();
  bool _above = true;
  _LastEdited _lastEdited = _LastEdited.none;

  @override
  void initState() {
    super.initState();
    _priceController.text = widget.referencePrice.toStringAsFixed(widget.digits);
    _pipsController.text = '0';
  }

  @override
  void didUpdateWidget(covariant PricePointsCalculator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.referencePrice == widget.referencePrice && oldWidget.pipSize == widget.pipSize) return;
    if (_lastEdited == _LastEdited.price) {
      _syncPipsFromPrice();
    } else {
      _syncPriceFromPips();
    }
  }

  @override
  void dispose() {
    _priceController.dispose();
    _pipsController.dispose();
    super.dispose();
  }

  void _onPriceChanged(String _) {
    _lastEdited = _LastEdited.price;
    _syncPipsFromPrice();
  }

  void _syncPipsFromPrice() {
    if (widget.pipSize <= 0) return;
    final price = double.tryParse(_priceController.text.trim());
    if (price == null) return;
    final pips = pointsBetween(priceA: widget.referencePrice, priceB: price, point: widget.pipSize);
    setState(() {
      _above = price >= widget.referencePrice;
      _pipsController.text = pips.toStringAsFixed(1);
    });
  }

  void _onPipsChanged(String _) {
    _lastEdited = _LastEdited.pips;
    _syncPriceFromPips();
  }

  void _syncPriceFromPips() {
    if (widget.pipSize <= 0) return;
    final pips = double.tryParse(_pipsController.text.trim());
    if (pips == null) return;
    final price = priceFromPoints(referencePrice: widget.referencePrice, points: pips, point: widget.pipSize, above: _above);
    setState(() => _priceController.text = price.toStringAsFixed(widget.digits));
  }

  void _onDirectionChanged(bool above) {
    setState(() => _above = above);
    _syncPriceFromPips();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Price ↔ Pips Calculator', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              '${widget.referenceLabel}: ${widget.referencePrice.toStringAsFixed(widget.digits)}',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _priceController,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: decimalInputFormatters,
                    decoration: const InputDecoration(labelText: 'Price'),
                    onChanged: _onPriceChanged,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _pipsController,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: decimalInputFormatters,
                    decoration: const InputDecoration(labelText: 'Pips'),
                    onChanged: _onPipsChanged,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: true, label: Text('Above reference')),
                ButtonSegment(value: false, label: Text('Below reference')),
              ],
              selected: {_above},
              onSelectionChanged: (selection) => _onDirectionChanged(selection.first),
            ),
          ],
        ),
      ),
    );
  }
}
