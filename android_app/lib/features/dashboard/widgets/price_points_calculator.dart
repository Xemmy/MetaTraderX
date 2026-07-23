import 'package:flutter/material.dart';

import '../../../core/utils/price_points_converter.dart';

enum _LastEdited { none, price, points }

/// Bidirectional Price <-> Points calculator: editing either field updates
/// the other against [referencePrice], formatting the price to [digits]
/// decimal places so it reads correctly for both 3-decimal (JPY-style) and
/// 5-decimal (majors) pairs -- or any other digit count a broker uses.
///
/// When [referencePrice] itself moves (a new tick), whichever field the
/// trader *didn't* just edit is recomputed from the one they did -- so
/// typing a target price doesn't get silently rewritten by the next tick,
/// but a points distance stays correct as the market moves.
class PricePointsCalculator extends StatefulWidget {
  const PricePointsCalculator({
    super.key,
    required this.referencePrice,
    required this.point,
    required this.digits,
    this.referenceLabel = 'Reference price',
  });

  final double referencePrice;
  final double point;
  final int digits;
  final String referenceLabel;

  @override
  State<PricePointsCalculator> createState() => _PricePointsCalculatorState();
}

class _PricePointsCalculatorState extends State<PricePointsCalculator> {
  final _priceController = TextEditingController();
  final _pointsController = TextEditingController();
  bool _above = true;
  _LastEdited _lastEdited = _LastEdited.none;

  @override
  void initState() {
    super.initState();
    _priceController.text = widget.referencePrice.toStringAsFixed(widget.digits);
    _pointsController.text = '0';
  }

  @override
  void didUpdateWidget(covariant PricePointsCalculator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.referencePrice == widget.referencePrice && oldWidget.point == widget.point) return;
    if (_lastEdited == _LastEdited.price) {
      _syncPointsFromPrice();
    } else {
      _syncPriceFromPoints();
    }
  }

  @override
  void dispose() {
    _priceController.dispose();
    _pointsController.dispose();
    super.dispose();
  }

  void _onPriceChanged(String _) {
    _lastEdited = _LastEdited.price;
    _syncPointsFromPrice();
  }

  void _syncPointsFromPrice() {
    if (widget.point <= 0) return;
    final price = double.tryParse(_priceController.text.trim());
    if (price == null) return;
    final points = pointsBetween(priceA: widget.referencePrice, priceB: price, point: widget.point);
    setState(() {
      _above = price >= widget.referencePrice;
      _pointsController.text = points.toStringAsFixed(1);
    });
  }

  void _onPointsChanged(String _) {
    _lastEdited = _LastEdited.points;
    _syncPriceFromPoints();
  }

  void _syncPriceFromPoints() {
    if (widget.point <= 0) return;
    final points = double.tryParse(_pointsController.text.trim());
    if (points == null) return;
    final price = priceFromPoints(referencePrice: widget.referencePrice, points: points, point: widget.point, above: _above);
    setState(() => _priceController.text = price.toStringAsFixed(widget.digits));
  }

  void _onDirectionChanged(bool above) {
    setState(() => _above = above);
    _syncPriceFromPoints();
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
            Text('Price ↔ Points Calculator', style: theme.textTheme.titleMedium),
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
                    decoration: const InputDecoration(labelText: 'Price'),
                    onChanged: _onPriceChanged,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _pointsController,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Points'),
                    onChanged: _onPointsChanged,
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
