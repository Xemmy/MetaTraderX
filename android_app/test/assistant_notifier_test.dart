import 'dart:async';

import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/assistant/state/assistant_turn.dart';
import 'package:android_app/features/dashboard/state/dashboard_notifier.dart';
import 'package:flutter_test/flutter_test.dart';

/// Same stand-in shape as dashboard_notifier_symbol_watch_test.dart's own
/// fake, scoped to what the AI Assistant round trip needs: capturing what
/// askAssistant() actually sent, and a switch to simulate "not connected".
class _FakeWebSocketService extends WebSocketService {
  final _status = StreamController<WebSocketConnectionStatus>.broadcast();
  final _msgs = StreamController<BridgeInboundMessage>.broadcast();
  final _err = StreamController<String?>.broadcast();
  final _latency = StreamController<int>.broadcast();

  final List<({String question, Map<String, dynamic> context, String? accountId, List<Map<String, String>> history})>
      assistantCalls = [];
  bool connected = true;
  final List<bool> allowProposalsSent = [];

  @override
  Stream<WebSocketConnectionStatus> get statusStream => _status.stream;
  @override
  Stream<BridgeInboundMessage> get messages => _msgs.stream;
  @override
  Stream<String?> get errorStream => _err.stream;
  @override
  Stream<int> get latencyStream => _latency.stream;

  void emitMessage(BridgeInboundMessage message) => _msgs.add(message);

  @override
  bool sendAssistantQuestion(
    String question,
    Map<String, dynamic> context, {
    String? accountId,
    List<Map<String, String>> history = const [],
    bool allowProposals = false,
  }) {
    if (!connected) return false;
    allowProposalsSent.add(allowProposals);
    assistantCalls.add((question: question, context: context, accountId: accountId, history: history));
    return true;
  }

  Future<void> disposeFake() async {
    await _status.close();
    await _msgs.close();
    await _err.close();
    await _latency.close();
  }
}

void main() {
  late _FakeWebSocketService fakeService;
  late DashboardNotifier notifier;

  setUp(() {
    fakeService = _FakeWebSocketService();
    notifier = DashboardNotifier(fakeService);
  });

  tearDown(() async {
    notifier.dispose();
    await fakeService.disposeFake();
  });

  group('assistant settings proposals', () {
    test('a local command makes no bridge call and yields a proposal turn', () {
      notifier.askAssistant('kill switch 8%', proposalsEnabled: true);

      expect(fakeService.assistantCalls, isEmpty);
      final turn = notifier.state.assistantConversation.single;
      expect(turn.isPending, isFalse);
      expect(turn.proposals.single.payload, {
        'killSwitch': {'maxDrawdownPercent': 8.0}
      });
      expect(notifier.state.isAssistantResponding, isFalse);
    });

    test('with the flag off the parser is skipped and allowProposals is not sent', () {
      notifier.askAssistant('kill switch 8%');
      expect(fakeService.assistantCalls, hasLength(1));
      expect(fakeService.allowProposalsSent, [false]);
    });

    test('a non-command goes to the bridge with allowProposals true', () {
      notifier.askAssistant('tighten my kill switch to 8 percent please', proposalsEnabled: true);
      expect(fakeService.allowProposalsSent, [true]);
    });

    test('bridge proposals are parsed strictly; bad ones are dropped', () async {
      notifier.askAssistant('tighten my kill switch', proposalsEnabled: true);
      fakeService.emitMessage(
        const BridgeBroadcastMessage(
          type: MessageType.assistantResponse,
          payload: {
            'answer': 'Proposed.',
            'proposals': [
              {
                'id': 'a',
                'command': 'SET_EA_CONFIG',
                'payload': {
                  'killSwitch': {'maxDrawdownPercent': 8}
                }
              },
              {'id': 'b', 'command': 'NUKE_ALL', 'payload': {}},
            ],
          },
          timestamp: 0,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(notifier.state.assistantConversation.single.proposals.map((p) => p.id), ['a']);
    });

    test('proposals are ignored when the question did not opt in', () async {
      notifier.askAssistant('hello there');
      fakeService.emitMessage(
        const BridgeBroadcastMessage(
          type: MessageType.assistantResponse,
          payload: {
            'answer': 'Hi.',
            'proposals': [
              {
                'id': 'a',
                'command': 'SET_EA_CONFIG',
                'payload': {
                  'killSwitch': {'maxDrawdownPercent': 8}
                }
              },
            ],
          },
          timestamp: 0,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(notifier.state.assistantConversation.single.proposals, isEmpty);
    });

    test('applying while disconnected is refused as stale and sends nothing', () {
      notifier.askAssistant('kill switch 8%', proposalsEnabled: true);
      final p = notifier.state.assistantConversation.single.proposals.single;
      expect(notifier.applyAssistantProposal(p), isFalse);
      expect(notifier.state.proposalOutcomes[p.id]?.status, ProposalStatus.stale);
    });
  });

  group('askAssistant', () {
    test('appends a pending turn and sets isAssistantResponding immediately', () {
      notifier.askAssistant('Where is my drawdown?');

      expect(notifier.state.assistantConversation, hasLength(1));
      expect(notifier.state.assistantConversation.single.question, 'Where is my drawdown?');
      expect(notifier.state.assistantConversation.single.isPending, isTrue);
      expect(notifier.state.isAssistantResponding, isTrue);
    });

    test('sends the question and a context payload over the WebSocket', () {
      notifier.askAssistant('What is costing me most?');

      expect(fakeService.assistantCalls, hasLength(1));
      expect(fakeService.assistantCalls.single.question, 'What is costing me most?');
      expect(fakeService.assistantCalls.single.context, isA<Map<String, dynamic>>());
    });

    test('an ASSISTANT_RESPONSE fills in the pending turn and clears the loading flag', () async {
      notifier.askAssistant('Is this a trending market?');
      fakeService.emitMessage(
        const BridgeBroadcastMessage(
          type: MessageType.assistantResponse,
          payload: {'answer': 'XAUUSD is ranging.'},
          timestamp: 0,
        ),
      );
      await Future<void>.delayed(Duration.zero);

      final turn = notifier.state.assistantConversation.single;
      expect(turn.answer, 'XAUUSD is ranging.');
      expect(turn.error, isNull);
      expect(turn.isPending, isFalse);
      expect(notifier.state.isAssistantResponding, isFalse);
    });

    test('an ASSISTANT_UNAVAILABLE error resolves the turn as an error, not a generic order-feedback toast', () async {
      notifier.askAssistant('What is my biggest exposure?');
      fakeService.emitMessage(
        const BridgeErrorMessage(code: 'ASSISTANT_UNAVAILABLE', detail: 'no key configured', timestamp: 0),
      );
      await Future<void>.delayed(Duration.zero);

      final turn = notifier.state.assistantConversation.single;
      expect(turn.answer, isNull);
      expect(turn.error, isNotNull);
      expect(turn.error, contains('no key configured'));
      expect(notifier.state.isAssistantResponding, isFalse);
      // The whole point of intercepting ASSISTANT_* codes ahead of the
      // generic BridgeErrorMessage arm: no snackbar-shaped feedback either.
      expect(notifier.state.lastOrderFeedback, isNull);
    });

    test('an ASSISTANT_PROVIDER_ERROR likewise resolves inline, never as order feedback', () async {
      notifier.askAssistant('What rules are armed?');
      fakeService.emitMessage(
        const BridgeErrorMessage(code: 'ASSISTANT_PROVIDER_ERROR', detail: 'upstream timed out', timestamp: 0),
      );
      await Future<void>.delayed(Duration.zero);

      expect(notifier.state.assistantConversation.single.error, isNotNull);
      expect(notifier.state.lastOrderFeedback, isNull);
    });

    test('a non-assistant error still surfaces as ordinary order feedback, untouched', () async {
      notifier.askAssistant('Where is my drawdown?');
      fakeService.emitMessage(
        const BridgeErrorMessage(code: 'INVALID_PAYLOAD', detail: 'bad payload', timestamp: 0),
      );
      await Future<void>.delayed(Duration.zero);

      // The assistant turn is untouched by an unrelated error...
      expect(notifier.state.assistantConversation.single.isPending, isTrue);
      // ...which still becomes ordinary order feedback, same as before this
      // feature existed.
      expect(notifier.state.lastOrderFeedback?.success, isFalse);
    });

    test('resolves the turn as an error, not silently, when there is no live connection', () {
      fakeService.connected = false;
      notifier.askAssistant('Where is my drawdown?');

      final turn = notifier.state.assistantConversation.single;
      expect(turn.error, 'Not connected to the bridge');
      expect(notifier.state.isAssistantResponding, isFalse);
      expect(fakeService.assistantCalls, isEmpty);
    });

    test('the first question carries no history', () {
      notifier.askAssistant('First question');
      expect(fakeService.assistantCalls.single.history, isEmpty);
    });

    test('a follow-up replays earlier answered turns as history, oldest first', () async {
      notifier.askAssistant('Where is my drawdown?');
      fakeService.emitMessage(
        const BridgeBroadcastMessage(type: MessageType.assistantResponse, payload: {'answer': '2% of 20%.'}, timestamp: 0),
      );
      await Future<void>.delayed(Duration.zero);

      notifier.askAssistant('and why?');

      expect(fakeService.assistantCalls.last.history, [
        {'question': 'Where is my drawdown?', 'answer': '2% of 20%.'},
      ]);
    });

    test('an errored turn is not replayed as history', () async {
      notifier.askAssistant('Broken question');
      fakeService.emitMessage(
        const BridgeErrorMessage(code: 'ASSISTANT_PROVIDER_ERROR', detail: 'upstream timed out', timestamp: 0),
      );
      await Future<void>.delayed(Duration.zero);

      notifier.askAssistant('Retry of it');

      expect(fakeService.assistantCalls.last.history, isEmpty);
    });

    test('toolsUsed from ASSISTANT_RESPONSE lands on the turn, ignoring non-string entries', () async {
      notifier.askAssistant('What lost me money this week?');
      fakeService.emitMessage(
        const BridgeBroadcastMessage(
          type: MessageType.assistantResponse,
          payload: {
            'answer': 'XAUUSD, -120.',
            'toolsUsed': ['get_trade_history_summary', 7, 'get_positions'],
          },
          timestamp: 0,
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(notifier.state.assistantConversation.single.toolsUsed, ['get_trade_history_summary', 'get_positions']);
    });

    test('a response without toolsUsed leaves it empty', () async {
      notifier.askAssistant('Where is my drawdown?');
      fakeService.emitMessage(
        const BridgeBroadcastMessage(type: MessageType.assistantResponse, payload: {'answer': 'ok'}, timestamp: 0),
      );
      await Future<void>.delayed(Duration.zero);

      expect(notifier.state.assistantConversation.single.toolsUsed, isEmpty);
    });

    test('a second question appends rather than replacing the first turn', () async {
      notifier.askAssistant('First question');
      fakeService.emitMessage(
        const BridgeBroadcastMessage(type: MessageType.assistantResponse, payload: {'answer': 'First answer'}, timestamp: 0),
      );
      await Future<void>.delayed(Duration.zero);
      notifier.askAssistant('Second question');

      expect(notifier.state.assistantConversation, hasLength(2));
      expect(notifier.state.assistantConversation.first.answer, 'First answer');
      expect(notifier.state.assistantConversation.last.isPending, isTrue);
    });
  });
}
