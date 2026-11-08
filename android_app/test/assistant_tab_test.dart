import 'dart:async';

import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/assistant/screens/assistant_tab.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Same stand-in shape as assistant_notifier_test.dart's fake, wired
/// through the real ProviderScope this time so the widget's own text field
/// / send button / chip-prefill wiring is exercised end to end.
class _FakeWebSocketService extends WebSocketService {
  final _status = StreamController<WebSocketConnectionStatus>.broadcast();
  final _msgs = StreamController<BridgeInboundMessage>.broadcast();
  final _err = StreamController<String?>.broadcast();
  final _latency = StreamController<int>.broadcast();

  final List<String> questionsSent = [];

  @override
  Stream<WebSocketConnectionStatus> get statusStream => _status.stream;
  @override
  Stream<BridgeInboundMessage> get messages => _msgs.stream;
  @override
  Stream<String?> get errorStream => _err.stream;
  @override
  Stream<int> get latencyStream => _latency.stream;

  void emitMessage(BridgeInboundMessage message) => _msgs.add(message);
  void emitStatus(WebSocketConnectionStatus s) => _status.add(s);

  final List<Map<String, Object?>> eaConfigSent = [];
  @override
  bool sendSetEaConfig(Map<String, Object?> payloadJson, {String? accountId}) {
    eaConfigSent.add(payloadJson);
    return true;
  }

  @override
  bool sendAssistantQuestion(
    String question,
    Map<String, dynamic> context, {
    String? accountId,
    List<Map<String, String>> history = const [],
    bool allowProposals = false,
  }) {
    questionsSent.add(question);
    return true;
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(const {});
  });

  Widget pumpable(_FakeWebSocketService service) {
    return ProviderScope(
      overrides: [webSocketServiceProvider.overrideWithValue(service)],
      child: const MaterialApp(home: Scaffold(body: AssistantTab())),
    );
  }

  testWidgets('the (i) button reveals the data-sharing note', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [webSocketServiceProvider.overrideWithValue(_FakeWebSocketService())],
        child: const MaterialApp(home: AssistantPage()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('sent to the AI provider'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('assistant-info-button')));
    await tester.pumpAndSettle();

    expect(find.textContaining('sent to the AI provider'), findsOneWidget);
    // The last sentence must not hide behind the system navigation bar.
    final bottom = tester.getBottomLeft(find.textContaining('close a trade')).dy;
    expect(bottom, lessThanOrEqualTo(tester.view.physicalSize.height / tester.view.devicePixelRatio));
  });

  testWidgets('starts with an empty state and four starter cards', (tester) async {
    await tester.pumpWidget(pumpable(_FakeWebSocketService()));
    await tester.pumpAndSettle();

    expect(find.text('Ask about your account'), findsOneWidget);
    expect(find.text('Where is my drawdown?'), findsOneWidget);
  });

  testWidgets('tapping a quick-fill pill puts its text in the question box without sending it', (tester) async {
    final service = _FakeWebSocketService();
    await tester.pumpWidget(pumpable(service));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Where is my drawdown?').first);
    await tester.pump();

    final field = tester.widget<TextField>(find.byKey(const ValueKey('assistant-question-field')));
    expect(field.controller!.text, 'Where is my drawdown?');
    expect(service.questionsSent, isEmpty);
  });

  testWidgets('typing a free-form question and tapping send asks the assistant', (tester) async {
    final service = _FakeWebSocketService();
    await tester.pumpWidget(pumpable(service));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const ValueKey('assistant-question-field')), 'Should I close XAUUSD?');
    await tester.tap(find.byKey(const ValueKey('assistant-send-button')));
    await tester.pump();

    expect(service.questionsSent, ['Should I close XAUUSD?']);
    expect(find.text('Should I close XAUUSD?'), findsOneWidget);
    expect(find.text('Thinking…'), findsOneWidget);
  });

  testWidgets('sending an empty question does nothing', (tester) async {
    final service = _FakeWebSocketService();
    await tester.pumpWidget(pumpable(service));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('assistant-send-button')));
    await tester.pump();

    expect(service.questionsSent, isEmpty);
    expect(find.text('Thinking…'), findsNothing);
  });

  testWidgets('an ASSISTANT_RESPONSE replaces the loading indicator with the answer text', (tester) async {
    final service = _FakeWebSocketService();
    await tester.pumpWidget(pumpable(service));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const ValueKey('assistant-question-field')), 'Is this market trending?');
    await tester.tap(find.byKey(const ValueKey('assistant-send-button')));
    await tester.pump();
    expect(find.text('Thinking…'), findsOneWidget);

    service.emitMessage(
      const BridgeBroadcastMessage(
        type: MessageType.assistantResponse,
        payload: {'answer': 'XAUUSD is ranging, ADX 18.'},
        timestamp: 0,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Thinking…'), findsNothing);
    expect(find.text('XAUUSD is ranging, ADX 18.'), findsOneWidget);
  });

  testWidgets('an answer that used lookups says what it looked at; one that did not shows no such line', (tester) async {
    final service = _FakeWebSocketService();
    await tester.pumpWidget(pumpable(service));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const ValueKey('assistant-question-field')), 'What lost me money this week?');
    await tester.tap(find.byKey(const ValueKey('assistant-send-button')));
    await tester.pump();
    service.emitMessage(
      const BridgeBroadcastMessage(
        type: MessageType.assistantResponse,
        payload: {
          'answer': 'XAUUSD lost 120.',
          'toolsUsed': ['get_trade_history_summary', 'get_trade_history', 'get_structure'],
        },
        timestamp: 0,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('assistant-tools-used')), findsOneWidget);
    // The summary and raw-rows lookups share one label.
    expect(find.text('Looked at: trade history · market structure'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('assistant-question-field')), 'Thanks');
    await tester.tap(find.byKey(const ValueKey('assistant-send-button')));
    await tester.pump();
    service.emitMessage(
      const BridgeBroadcastMessage(type: MessageType.assistantResponse, payload: {'answer': 'Anytime.'}, timestamp: 0),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('assistant-tools-used')), findsOneWidget);
  });

  testWidgets('the send button disables while a question is in flight', (tester) async {
    final service = _FakeWebSocketService();
    await tester.pumpWidget(pumpable(service));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const ValueKey('assistant-question-field')), 'First question');
    await tester.tap(find.byKey(const ValueKey('assistant-send-button')));
    await tester.pump();

    final button = tester.widget<IconButton>(find.byKey(const ValueKey('assistant-send-button')));
    expect(button.onPressed, isNull);
  });

  testWidgets('an ASSISTANT_UNAVAILABLE error renders inline as an error, not a snackbar', (tester) async {
    final service = _FakeWebSocketService();
    await tester.pumpWidget(pumpable(service));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const ValueKey('assistant-question-field')), 'What is my biggest exposure?');
    await tester.tap(find.byKey(const ValueKey('assistant-send-button')));
    await tester.pump();

    service.emitMessage(
      const BridgeErrorMessage(code: 'ASSISTANT_UNAVAILABLE', detail: 'no key configured', timestamp: 0),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('no key configured'), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('an errored last turn offers Retry, which asks the same question again', (tester) async {
    final service = _FakeWebSocketService();
    await tester.pumpWidget(pumpable(service));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const ValueKey('assistant-question-field')), 'Exposure?');
    await tester.tap(find.byKey(const ValueKey('assistant-send-button')));
    await tester.pump();
    service.emitMessage(const BridgeErrorMessage(code: 'ASSISTANT_UNAVAILABLE', detail: 'boom', timestamp: 0));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('assistant-retry-button')));
    await tester.pump();

    expect(service.questionsSent, ['Exposure?', 'Exposure?']);
  });

  group('settings proposal card', () {
    Future<_FakeWebSocketService> openWithFlag(WidgetTester tester) async {
      SharedPreferences.setMockInitialValues(const {
        'feature_show_assistant': true,
        'feature_assistant_settings_changes': true,
      });
      final service = _FakeWebSocketService();
      await tester.pumpWidget(pumpable(service));
      await tester.pumpAndSettle();
      service.emitStatus(WebSocketConnectionStatus.connected);
      await tester.pumpAndSettle();
      return service;
    }

    Future<void> ask(WidgetTester tester, String text) async {
      await tester.enterText(find.byKey(const ValueKey('assistant-question-field')), text);
      await tester.tap(find.byKey(const ValueKey('assistant-send-button')));
      await tester.pumpAndSettle();
    }

    testWidgets('a local command shows a card with no bridge call; Apply -> confirm sends an ai- request', (tester) async {
      final service = await openWithFlag(tester);
      await ask(tester, 'auto tp 30 pips');

      expect(service.questionsSent, isEmpty);
      expect(find.text('Suggested change'), findsOneWidget);
      expect(find.textContaining('Auto TP:'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('assistant-proposal-apply')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('assistant-proposal-confirm')));
      await tester.pumpAndSettle();

      expect(service.eaConfigSent, hasLength(1));
      expect(service.eaConfigSent.single['requestId'], startsWith('ai-'));
      expect(service.eaConfigSent.single['manualTpGuard'], containsPair('pips', 30.0));
    });

    testWidgets('turning the kill switch off needs DISABLE typed', (tester) async {
      final service = await openWithFlag(tester);
      await ask(tester, 'kill switch off');

      await tester.tap(find.byKey(const ValueKey('assistant-proposal-apply')));
      await tester.pumpAndSettle();
      FilledButton confirm() => tester.widget<FilledButton>(find.byKey(const ValueKey('assistant-proposal-confirm')));
      expect(confirm().onPressed, isNull);

      await tester.enterText(find.byKey(const ValueKey('assistant-proposal-typed')), 'disable');
      await tester.pump();
      expect(confirm().onPressed, isNull);

      await tester.enterText(find.byKey(const ValueKey('assistant-proposal-typed')), 'DISABLE');
      await tester.pump();
      expect(confirm().onPressed, isNotNull);
      await tester.tap(find.byKey(const ValueKey('assistant-proposal-confirm')));
      await tester.pumpAndSettle();
      expect(service.eaConfigSent.single['killSwitch'], {'maxDrawdownPercent': 0.0});
    });

    testWidgets('Auto SL above 25 % needs the tick box', (tester) async {
      final service = await openWithFlag(tester);
      await ask(tester, 'auto sl 30%');

      await tester.tap(find.byKey(const ValueKey('assistant-proposal-apply')));
      await tester.pumpAndSettle();
      FilledButton confirm() => tester.widget<FilledButton>(find.byKey(const ValueKey('assistant-proposal-confirm')));
      expect(confirm().onPressed, isNull);
      await tester.tap(find.byKey(const ValueKey('assistant-proposal-tick')));
      await tester.pump();
      expect(confirm().onPressed, isNotNull);
      expect(service.eaConfigSent, isEmpty);
    });

    testWidgets('a dropped connection makes the card stale and disables Apply', (tester) async {
      final service = await openWithFlag(tester);
      await ask(tester, 'auto tp off');
      service.emitStatus(WebSocketConnectionStatus.disconnected);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('assistant-proposal-stale')), findsOneWidget);
      expect(tester.widget<FilledButton>(find.byKey(const ValueKey('assistant-proposal-apply'))).onPressed, isNull);
    });

    testWidgets('with the flag off a command goes to the bridge and no card appears', (tester) async {
      SharedPreferences.setMockInitialValues(const {'feature_show_assistant': true});
      final service = _FakeWebSocketService();
      await tester.pumpWidget(pumpable(service));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('assistant-question-field')), 'auto tp 30 pips');
      await tester.tap(find.byKey(const ValueKey('assistant-send-button')));
      await tester.pump();
      expect(service.questionsSent, ['auto tp 30 pips']);
      expect(find.text('Suggested change'), findsNothing);
    });
  });
}
