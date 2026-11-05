import 'dart:async';

import 'package:android_app/core/models/account_snapshot.dart';
import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/dashboard/state/dashboard_notifier.dart';
import 'package:android_app/features/dashboard/state/dashboard_state.dart';
import 'package:android_app/features/main/state/selected_tab_provider.dart';
import 'package:android_app/features/main/widgets/connection_banner.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeWebSocketService extends WebSocketService {
  final _status = StreamController<WebSocketConnectionStatus>.broadcast();
  final _msgs = StreamController<BridgeInboundMessage>.broadcast();
  final _err = StreamController<String?>.broadcast();
  final _latency = StreamController<int>.broadcast();

  int reconnectNowCalls = 0;
  int reconnectAfterResumeCalls = 0;

  @override
  Stream<WebSocketConnectionStatus> get statusStream => _status.stream;
  @override
  Stream<BridgeInboundMessage> get messages => _msgs.stream;
  @override
  Stream<String?> get errorStream => _err.stream;
  @override
  Stream<int> get latencyStream => _latency.stream;

  @override
  void reconnectNow() => reconnectNowCalls++;

  @override
  void reconnectAfterResume() => reconnectAfterResumeCalls++;

  Future<void> disposeFake() async {
    await _status.close();
    await _msgs.close();
    await _err.close();
    await _latency.close();
  }
}

void main() {
  group('connectionNoticeFor', () {
    ConnectionNotice? notice(
      WebSocketConnectionStatus status, {
      bool stale = false,
      bool accountStale = false,
      bool elsewhere = false,
    }) => connectionNoticeFor(
      status: status,
      telemetryStale: stale,
      selectedAccountStale: accountStale,
      connectionShownElsewhere: elsewhere,
    );

    test('a healthy link says nothing', () {
      expect(notice(WebSocketConnectionStatus.connected), isNull);
    });

    test('connecting, reconnecting and offline each say so', () {
      expect(notice(WebSocketConnectionStatus.connecting), ConnectionNotice.reconnecting);
      expect(notice(WebSocketConnectionStatus.reconnecting), ConnectionNotice.reconnecting);
      expect(notice(WebSocketConnectionStatus.disconnected), ConnectionNotice.offline);
    });

    test('a quiet bridge outranks a quiet terminal', () {
      expect(
        notice(WebSocketConnectionStatus.connected, stale: true, accountStale: true),
        ConnectionNotice.bridgeSilent,
      );
      expect(notice(WebSocketConnectionStatus.connected, accountStale: true), ConnectionNotice.terminalSilent);
    });

    test('where a pill already states the connection, only the silent states remain', () {
      expect(notice(WebSocketConnectionStatus.disconnected, elsewhere: true), isNull);
      expect(notice(WebSocketConnectionStatus.reconnecting, elsewhere: true), isNull);
      expect(notice(WebSocketConnectionStatus.connected, stale: true, elsewhere: true), ConnectionNotice.bridgeSilent);
      expect(
        notice(WebSocketConnectionStatus.connected, accountStale: true, elsewhere: true),
        ConnectionNotice.terminalSilent,
      );
    });
  });

  group('ConnectionBanner', () {
    late _FakeWebSocketService fake;
    late ProviderContainer container;

    setUp(() {
      SharedPreferences.setMockInitialValues(const {});
      fake = _FakeWebSocketService();
      container = ProviderContainer(overrides: [webSocketServiceProvider.overrideWithValue(fake)]);
    });

    tearDown(() async => fake.disposeFake());

    /// Inside the test body, not tearDown: DashboardNotifier runs a watchdog
    /// timer, and flutter_test checks for pending timers before tearDown.
    Future<void> done(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      container.dispose();
    }

    DashboardNotifier notifier() => container.read(dashboardProvider.notifier);

    void setState(DashboardState Function(DashboardState s) change) {
      final n = notifier();
      // ignore: invalid_use_of_protected_member
      n.state = change(n.state);
    }

    Future<void> pump(WidgetTester tester, {int tabIndex = kPositionsTabIndex}) async {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  ConnectionBanner(tabIndex: tabIndex),
                  const Spacer(),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('offline: says so and Retry reconnects now', (tester) async {
      setState((s) => s.copyWith(connectionStatus: WebSocketConnectionStatus.disconnected));
      await pump(tester);

      expect(find.textContaining('No connection to the bridge'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Retry'));
      expect(fake.reconnectNowCalls, 1);
      await done(tester);
    });

    testWidgets('reconnecting: says so, with nothing to press', (tester) async {
      setState((s) => s.copyWith(connectionStatus: WebSocketConnectionStatus.reconnecting));
      await pump(tester);
      expect(find.text('Reconnecting to the bridge…'), findsOneWidget);
      expect(find.byKey(const ValueKey('connection-banner-action')), findsNothing);
      await done(tester);
    });

    testWidgets('a quiet bridge: names it, and Reconnect forces a fresh socket', (tester) async {
      setState((s) => s.copyWith(connectionStatus: WebSocketConnectionStatus.connected, telemetryStale: true));
      await pump(tester);

      expect(find.textContaining("The bridge isn't answering"), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Reconnect'));
      expect(fake.reconnectAfterResumeCalls, 1);
      expect(fake.reconnectNowCalls, 0);
      await done(tester);
    });

    testWidgets("a quiet terminal on the selected account is named, not hidden", (tester) async {
      setState(
        (s) => s.copyWith(
          connectionStatus: WebSocketConnectionStatus.connected,
          accounts: {'a': const AccountSnapshot(balance: 1000, equity: 1000)},
          selectedAccountId: 'a',
          staleAccountIds: {'a'},
        ),
      );
      await pump(tester);
      expect(find.textContaining("terminal isn't reporting"), findsOneWidget);
      await done(tester);
    });

    testWidgets('a healthy link shows nothing, and the strip closes when it recovers', (tester) async {
      setState((s) => s.copyWith(connectionStatus: WebSocketConnectionStatus.disconnected));
      await pump(tester);
      expect(find.textContaining('No connection to the bridge'), findsOneWidget);

      setState((s) => s.copyWith(connectionStatus: WebSocketConnectionStatus.connected));
      await tester.pumpAndSettle();
      expect(find.textContaining('No connection to the bridge'), findsNothing);
      expect(find.byKey(const ValueKey('connection-banner-action')), findsNothing);
      await done(tester);
    });

    testWidgets("on the Dashboard the pill already says offline, so the banner doesn't repeat it", (tester) async {
      setState((s) => s.copyWith(connectionStatus: WebSocketConnectionStatus.disconnected));
      await pump(tester, tabIndex: kDashboardTabIndex);
      expect(find.textContaining('No connection to the bridge'), findsNothing);

      // ...but a quiet bridge is something the pill cannot show.
      setState((s) => s.copyWith(connectionStatus: WebSocketConnectionStatus.connected, telemetryStale: true));
      await tester.pumpAndSettle();
      expect(find.textContaining("The bridge isn't answering"), findsOneWidget);
      await done(tester);
    });
  });
}
