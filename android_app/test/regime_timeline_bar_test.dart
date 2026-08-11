import 'package:android_app/core/models/market_regime.dart';
import 'package:android_app/core/models/regime_history.dart';
import 'package:android_app/widgets/charts/regime_timeline_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

MarketRegimeStatus _status({
  String symbol = 'XAUUSD',
  MarketRegime regime = MarketRegime.ranging,
  RegimeDirection? direction,
  int timestamp = 0,
}) {
  return MarketRegimeStatus(
    symbol: symbol,
    regime: regime,
    adx: 0,
    atr: 0,
    smaSlopePips: 0,
    timestamp: timestamp,
    direction: direction,
  );
}

void main() {
  testWidgets('shows a placeholder with no readings yet', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: RegimeTimelineBar(history: RegimeHistory.empty))),
    );

    expect(find.text('No regime readings yet this session.'), findsOneWidget);
  });

  testWidgets('renders one segment per reading and names the latest state', (tester) async {
    final history = RegimeHistory.empty
        .append(_status(regime: MarketRegime.ranging, timestamp: 1))
        .append(_status(regime: MarketRegime.trending, direction: RegimeDirection.up, timestamp: 2));

    await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: RegimeTimelineBar(history: history))),
    );

    expect(find.text('Ranging'), findsOneWidget);
    expect(find.text('Trending'), findsOneWidget);
    expect(find.textContaining('Now: XAUUSD trending'), findsOneWidget);
    expect(find.byWidgetPredicate((w) => w is Container && w.color != null), findsWidgets);
  });
}
