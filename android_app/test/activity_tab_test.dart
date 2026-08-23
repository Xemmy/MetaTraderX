import 'dart:async';
import 'dart:convert';

import 'package:android_app/core/models/alert_rule.dart';
import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/activity/screens/activity_tab.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/dashboard/widgets/recent_activity_panel.dart';
import 'package:android_app/widgets/charts/gradient_line_chart.dart';
import 'package:android_app/widgets/charts/ring_progress_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// docs/ANALYTICS_PROGRESSIVE_DISCLOSURE_PLAN.md: ActivityTab collapses its
/// six surfaces into CollapsibleSectionCards, all collapsed on first build
/// with no persisted expand state. This suite pins that: nothing a collapsed
/// ExpansionTile would build is present until its header is tapped, and a
/// fresh mount is collapsed again regardless of what was expanded before.
///
/// Silent fake for dashboardProvider's WebSocketService dependency -- same
/// shape as dashboard_tab_test.dart's, minus the request-tracking that
/// suite needs and this one doesn't.
class _FakeWebSocketService extends WebSocketService {
  final _status = StreamController<WebSocketConnectionStatus>.broadcast();
  final _msgs = StreamController<BridgeInboundMessage>.broadcast();
  final _err = StreamController<String?>.broadcast();
  final _latency = StreamController<int>.broadcast();

  @override
  Stream<WebSocketConnectionStatus> get statusStream => _status.stream;
  @override
  Stream<BridgeInboundMessage> get messages => _msgs.stream;
  @override
  Stream<String?> get errorStream => _err.stream;
  @override
  Stream<int> get latencyStream => _latency.stream;

  void emitTradeUpdate({double profit = 25.0, String status = 'CLOSED'}) {
    _msgs.add(
      BridgeBroadcastMessage(
        type: MessageType.tradeUpdate,
        payload: {
          'orderId': 'order-1',
          'ticket': 1001,
          'status': status,
          'timestamp': 1735689600000,
          'profit': profit,
        },
        timestamp: 1735689600000,
      ),
    );
  }

  Future<void> disposeFake() async {
    await _status.close();
    await _msgs.close();
    await _err.close();
    await _latency.close();
  }
}

String _alertRulesJson(int count) => jsonEncode([
      for (var i = 0; i < count; i++)
        AlertRule(
          id: 'rule-$i',
          symbol: 'EURUSD',
          kind: AlertRuleKind.priceCross,
          direction: AlertDirection.up,
          threshold: 1.1,
          createdAt: DateTime(2026),
        ).toJson(),
    ]);

void main() {
  late _FakeWebSocketService fake;

  setUp(() {
    SharedPreferences.setMockInitialValues(const {});
    fake = _FakeWebSocketService();
  });

  tearDown(() async {
    await fake.disposeFake();
  });

  Future<void> pump(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 3000));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [webSocketServiceProvider.overrideWithValue(fake)],
        child: const MaterialApp(home: Scaffold(body: ActivityTab())),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('all six sections render collapsed on first mount', (tester) async {
    await pump(tester);

    for (final title in ['Market Watch', 'Alerts', 'Structure Map', 'News', 'Performance', 'Execution Log']) {
      expect(find.text(title), findsOneWidget, reason: '$title header missing');
    }

    // Nothing a collapsed ExpansionTile builds should be on screen.
    expect(find.byType(GradientLineChart), findsNothing);
    expect(find.byType(RingProgressChart), findsNothing);
    expect(find.byType(RecentActivityPanel), findsNothing);
    expect(find.byType(ReorderableListView), findsNothing);
    expect(find.text('Realized P/L'), findsNothing);
  });

  testWidgets('empty-state subtitles show before anything is expanded', (tester) async {
    // WatchlistNotifier starts from WatchlistRepository.defaultSymbols (5
    // starter pairs) whenever nothing is persisted, so this needs an
    // explicit empty list to reach Market Watch's own empty-state subtitle.
    SharedPreferences.setMockInitialValues(const {'market_watch_symbols': <String>[]});
    await pump(tester);

    expect(find.text('No pairs yet'), findsOneWidget);
    expect(find.text('No alerts set'), findsOneWidget);
    expect(find.text('Waiting for the first reading from the EA'), findsOneWidget);
    // Before the first GET_NEWS reply ever arrives, NewsFeed.unconfigured
    // reports available: false -- see news_feed.dart's doc comment.
    expect(find.text('Not configured'), findsOneWidget);
    expect(find.text('No closed trades yet'), findsOneWidget);
    expect(find.text('No trade activity yet'), findsOneWidget);
  });

  testWidgets('tapping Performance reveals its charts, tapping again hides them', (tester) async {
    await pump(tester);

    await tester.tap(find.text('Performance'));
    await tester.pumpAndSettle();

    expect(find.text('Realized P/L'), findsOneWidget);
    expect(find.text('Win Rate'), findsOneWidget);
    expect(find.text('EQUITY CURVE'), findsOneWidget);
    expect(find.text('GRID CYCLE WIN RATE'), findsOneWidget);
    expect(find.text('PER-SYMBOL PERFORMANCE'), findsOneWidget);
    expect(find.text('REGIME TIMELINE'), findsOneWidget);

    await tester.tap(find.text('Performance'));
    await tester.pumpAndSettle();

    expect(find.text('Realized P/L'), findsNothing);
    expect(find.text('EQUITY CURVE'), findsNothing);
  });

  testWidgets('a fresh mount is collapsed again -- no persisted expand state', (tester) async {
    await pump(tester);

    await tester.tap(find.text('Execution Log'));
    await tester.pumpAndSettle();
    expect(find.byType(RecentActivityPanel), findsOneWidget);

    // Remount from scratch, same as a fresh app launch. A second pumpWidget
    // with a structurally-identical tree would just update the existing
    // Element/State (including every ExpansionTile's expanded flag) rather
    // than rebuilding -- pumping an unrelated placeholder first forces a real
    // unmount, so the next pump() below is a genuine fresh mount.
    await tester.pumpWidget(const SizedBox.shrink());
    await pump(tester);
    expect(find.byType(RecentActivityPanel), findsNothing);
  });

  testWidgets('Alerts, News and Structure Map disappear with their flags off', (tester) async {
    SharedPreferences.setMockInitialValues(const {
      'feature_show_alerts': false,
      'feature_show_news': false,
      'feature_show_structure_map': false,
    });
    await pump(tester);

    expect(find.text('Market Watch'), findsOneWidget);
    expect(find.text('Performance'), findsOneWidget);
    expect(find.text('Execution Log'), findsOneWidget);
    expect(find.text('Alerts'), findsNothing);
    expect(find.text('News'), findsNothing);
    expect(find.text('Structure Map'), findsNothing);
  });

  testWidgets('Market Watch and Alerts subtitles count live state', (tester) async {
    SharedPreferences.setMockInitialValues({
      'market_watch_symbols': ['EURUSD', 'GBPUSD', 'USDJPY'],
      'alert_rules_v1': _alertRulesJson(2),
    });
    await pump(tester);

    expect(find.text('3 pairs'), findsOneWidget);
    expect(find.text('2 rules armed'), findsOneWidget);
  });

  testWidgets('Performance and Execution Log subtitles count live trade updates', (tester) async {
    await pump(tester);

    fake.emitTradeUpdate(profit: 42.5);
    await tester.pumpAndSettle();

    expect(find.text('+42.50 realized · 100% win rate'), findsOneWidget);
    expect(find.text('1 events'), findsOneWidget);
  });
}
