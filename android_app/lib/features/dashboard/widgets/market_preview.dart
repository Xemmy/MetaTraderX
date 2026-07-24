import 'package:flutter/material.dart';

/// Live Bid/Ask line shown above a form once the typed symbol's live tick
/// is available. Shared between the Market Order and Strategy X Grid forms.
class MarketPreview extends StatelessWidget {
  const MarketPreview({super.key, required this.bid, required this.ask});

  final double bid;
  final double ask;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          Expanded(child: Text('Bid: ${bid.toStringAsFixed(5)}')),
          Expanded(child: Text('Ask: ${ask.toStringAsFixed(5)}')),
        ],
      ),
    );
  }
}
