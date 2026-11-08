import 'dart:async';

import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/assistant/screens/assistant_tab.dart';
import 'package:android_app/features/assistant/state/assistant_turn.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/dashboard/state/dashboard_notifier.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
  bool sendAssistantQuestion(
    String question,
    Map<String, dynamic> context, {
    String? accountId,
    List<Map<String, String>> history = const [],
    bool allowProposals = false,
  }) => true;

  void emitStatus(WebSocketConnectionStatus s) => _status.add(s);

  Future<void> disposeFake() async {
    await _status.close();
    await _msgs.close();
    await _err.close();
    await _latency.close();
  }
}

void main() {
  group('a question in flight when the connection drops', () {
    late _FakeWebSocketService fake;
    late DashboardNotifier notifier;

    setUp(() {
      fake = _FakeWebSocketService();
      notifier = DashboardNotifier(fake);
    });

    tearDown(() async {
      notifier.dispose();
      await fake.disposeFake();
    });

    test('is resolved as failed (so Retry shows), not left "Thinking..." forever', () async {
      fake.emitStatus(WebSocketConnectionStatus.connected);
      await pumpEventQueue();
      notifier.askAssistant('Where is my drawdown?');
      expect(notifier.state.isAssistantResponding, isTrue);

      // The bridge answers on the connection that asked; after a drop that
      // answer can never arrive, reconnect or not.
      fake.emitStatus(WebSocketConnectionStatus.reconnecting);
      await pumpEventQueue();

      expect(notifier.state.isAssistantResponding, isFalse);
      final turn = notifier.state.assistantConversation.single;
      expect(turn.isPending, isFalse);
      expect(turn.error, 'The connection dropped before the answer arrived.');
    });

    test('a status that stays connected leaves the question pending', () async {
      fake.emitStatus(WebSocketConnectionStatus.connected);
      await pumpEventQueue();
      notifier.askAssistant('Is this a trending market?');
      fake.emitStatus(WebSocketConnectionStatus.connected);
      await pumpEventQueue();
      expect(notifier.state.isAssistantResponding, isTrue);
      expect(notifier.state.assistantConversation.single.isPending, isTrue);
    });
  });

  testWidgets('an answer copies to the clipboard in one tap', (tester) async {
    SharedPreferences.setMockInitialValues(const {});
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));

    final fake = _FakeWebSocketService();
    final container = ProviderContainer(overrides: [webSocketServiceProvider.overrideWithValue(fake)]);
    final n = container.read(dashboardProvider.notifier);
    // ignore: invalid_use_of_protected_member
    n.state = n.state.copyWith(
      assistantConversation: [
        AssistantTurn(question: 'Where is my drawdown?', at: DateTime(2026), answer: 'You have used 4.1% of 20%.'),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: AssistantPage()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('assistant-copy-button')));
    await tester.pump();
    expect(copied, 'You have used 4.1% of 20%.');
    expect(find.text('Answer copied'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    container.dispose();
    await fake.disposeFake();
  });
}
