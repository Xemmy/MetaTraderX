import 'dart:async';

import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/core/settings/archived_accounts_repository.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/main/screens/main_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The AppBar's account control: a compact chip opening EVERY account in a
/// vertical list (it replaced a dropdown that fought the title and the PANIC
/// button for width and cut long broker names off).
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

  @override
  bool sendGetRegimeSnapshot(Map<String, Object?> payloadJson, {String? accountId}) => true;
  @override
  bool sendSubscribeSymbols(List<String> symbols, {String? accountId}) => true;

  void account(String id, double equity) => _msgs.add(
    BridgeBroadcastMessage(
      type: MessageType.accountInfo,
      accountId: id,
      timestamp: 0,
      payload: {
        'broker': 'Broker $id',
        'accountId': id,
        'balance': equity,
        'equity': equity,
        'currency': 'USD',
        'leverage': 100,
        'server': 's',
      },
    ),
  );

  Future<void> disposeFake() async {
    await _status.close();
    await _msgs.close();
    await _err.close();
    await _latency.close();
  }
}

void main() {
  late _FakeWebSocketService fake;
  setUp(() {
    SharedPreferences.setMockInitialValues(const {});
    fake = _FakeWebSocketService();
  });
  tearDown(() async => fake.disposeFake());

  testWidgets('lists every account vertically and switches on tap', (tester) async {
    await tester.binding.setSurfaceSize(const Size(420, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final container = ProviderContainer(overrides: [webSocketServiceProvider.overrideWithValue(fake)]);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: MainScreen()),
      ),
    );
    for (final (id, eq) in [('1001', 1000.0), ('1002', 2000.0), ('1003', 3000.0), ('1004', 4000.0)]) {
      fake.account(id, eq);
    }
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.byKey(const ValueKey('account-switcher')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    final sheet = find.byType(BottomSheet);
    Finder row(String id) => find.descendant(of: sheet, matching: find.byKey(ValueKey('account-row-$id')));
    for (final id in ['1001', '1002', '1003', '1004']) {
      expect(row(id), findsOneWidget, reason: 'account $id missing from the switcher');
    }
    // Stacked top to bottom.
    expect(tester.getTopLeft(row('1004')).dy, greaterThan(tester.getTopLeft(row('1001')).dy));

    await tester.tap(row('1003'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(container.read(dashboardProvider).selectedAccountId, '1003');
    expect(find.byType(BottomSheet), findsNothing, reason: 'picking an account closes the sheet');

    // The notifier's watchdog is a periodic timer: tear the tree down and
    // dispose inside the test so it is cancelled before the timer check.
    await tester.pumpWidget(const SizedBox());
    container.dispose();
  });

  testWidgets('Select + Archive hides accounts from the list and files them in the Archived folder', (tester) async {
    await tester.binding.setSurfaceSize(const Size(420, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final container = ProviderContainer(overrides: [webSocketServiceProvider.overrideWithValue(fake)]);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: MainScreen()),
      ),
    );
    for (final (id, eq) in [('1001', 1000.0), ('1002', 2000.0), ('1003', 3000.0)]) {
      fake.account(id, eq);
    }
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(container.read(dashboardProvider).selectedAccountId, '1001');

    await tester.tap(find.byKey(const ValueKey('account-switcher')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    final sheet = find.byType(BottomSheet);
    Finder row(String id) => find.descendant(of: sheet, matching: find.byKey(ValueKey('account-row-$id')));

    await tester.tap(find.byKey(const ValueKey('account-select-toggle')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('account-check-1001')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('account-check-1002')));
    await tester.pump();
    // Ticking rows must not switch account or close the sheet.
    expect(find.byType(BottomSheet), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('account-bulk-archive')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(row('1001'), findsNothing);
    expect(row('1002'), findsNothing);
    expect(row('1003'), findsOneWidget);
    expect(container.read(archivedAccountsProvider), {'1001', '1002'});
    // The selected account was archived, so the selection moved to one that stays visible.
    expect(container.read(dashboardProvider).selectedAccountId, '1003');
    expect(find.text('Archived (2)'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('archived-accounts-section')));
    await tester.pump(const Duration(milliseconds: 300));
    // The opened folder is at the very bottom of the sheet; bring its row on screen first.
    await tester.ensureVisible(find.byKey(const ValueKey('account-unarchive-1002')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const ValueKey('account-unarchive-1002')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(row('1002'), findsOneWidget);
    expect(container.read(archivedAccountsProvider), {'1001'});

    await tester.pumpWidget(const SizedBox());
    container.dispose();
  });
}
