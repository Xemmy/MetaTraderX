import 'dart:async';

import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/managed_terminal.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/core/utils/wire_labels.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/dashboard/screens/add_account_screen.dart';
import 'package:android_app/features/dashboard/state/managed_terminals_provider.dart';
import 'package:android_app/features/dashboard/widgets/managed_terminals_section.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Captures the terminal-management sends; everything else is inert.
class _FakeWebSocketService extends WebSocketService {
  final _status = StreamController<WebSocketConnectionStatus>.broadcast();
  final _msgs = StreamController<BridgeInboundMessage>.broadcast();
  final _err = StreamController<String?>.broadcast();
  final _latency = StreamController<int>.broadcast();

  int listCalls = 0;
  final List<AddAccountRequest> adds = [];
  final List<({String login, String? password})> restarts = [];
  final List<String> stops = [];
  final List<String> starts = [];
  final List<String> deletes = [];
  bool connected = true;

  @override
  Stream<WebSocketConnectionStatus> get statusStream => _status.stream;
  @override
  Stream<BridgeInboundMessage> get messages => _msgs.stream;
  @override
  Stream<String?> get errorStream => _err.stream;
  @override
  Stream<int> get latencyStream => _latency.stream;

  void emitMessage(BridgeInboundMessage message) => _msgs.add(message);
  void emitStatus(WebSocketConnectionStatus status) => _status.add(status);

  @override
  bool sendListManagedTerminals() {
    listCalls++;
    return connected;
  }

  @override
  bool sendAddAccount(AddAccountRequest request) {
    if (!connected) return false;
    adds.add(request);
    return true;
  }

  @override
  bool sendRestartTerminal(String login, {String? password}) {
    if (!connected) return false;
    restarts.add((login: login, password: password));
    return true;
  }

  @override
  bool sendStopTerminal(String login) {
    if (!connected) return false;
    stops.add(login);
    return true;
  }

  @override
  bool sendStartTerminal(String login, {String? password}) {
    if (!connected) return false;
    starts.add(login);
    return true;
  }

  @override
  bool sendDeleteTerminal(String login) {
    if (!connected) return false;
    deletes.add(login);
    return true;
  }

  Future<void> disposeFake() async {
    await _status.close();
    await _msgs.close();
    await _err.close();
    await _latency.close();
  }
}

BridgeBroadcastMessage _list(Map<String, dynamic> payload) =>
    BridgeBroadcastMessage(type: MessageType.managedTerminals, payload: payload, timestamp: 1);

const _terminalJson = {
  'login': '25049779',
  'server': 'Exness-MT5Real8',
  'preset': 'Standard_Account',
  'state': 'running',
  'addedAt': 1700000000000,
};

void main() {
  // The terminal menu reads the archived-accounts preference.
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('ManagedTerminal models', () {
    test('parses standby and removed, which older bridges omit', () {
      final t = ManagedTerminal.fromJson({..._terminalJson, 'state': 'stopped', 'standby': true});
      expect(t.standby, isTrue);
      expect(t.removed, isFalse);
      final old = ManagedTerminal.fromJson(_terminalJson);
      expect(old.standby, isFalse);
      expect(old.removed, isFalse);
    });

    test('parses a MANAGED_TERMINALS payload', () {
      final list = ManagedTerminals.fromJson({
        'available': true,
        'maxTerminals': 10,
        'terminals': [_terminalJson],
      });
      expect(list.available, isTrue);
      expect(list.maxTerminals, 10);
      expect(list.terminals.single.login, '25049779');
      expect(list.terminals.single.state, ManagedTerminalState.running);
      expect(list.terminals.single.lastError, isNull);
    });

    test('an unknown state from a newer bridge reads as not connected, never running', () {
      final t = ManagedTerminal.fromJson({..._terminalJson, 'state': 'hibernating'});
      expect(t.state, ManagedTerminalState.notConnected);
    });

    test('parses the starting step and clone progress', () {
      final t = ManagedTerminal.fromJson({..._terminalJson, 'state': 'starting', 'stage': 'cloning', 'progress': 50});
      expect(t.stage, ManagedTerminalStage.cloning);
      expect(t.progress, 50);
      // Step 1 of 4, half-way through the copy.
      expect(t.startProgress, closeTo(0.125, 1e-9));
      expect(ManagedTerminal.fromJson({..._terminalJson, 'state': 'starting', 'stage': 'logging_in'}).stage,
          ManagedTerminalStage.loggingIn);
    });

    test('an unknown step reads as none, and a running terminal has no start progress', () {
      final unknown = ManagedTerminal.fromJson({..._terminalJson, 'state': 'starting', 'stage': 'teleporting'});
      expect(unknown.stage, isNull);
      expect(unknown.startProgress, isNull);
      final running = ManagedTerminal.fromJson({..._terminalJson, 'stage': 'cloning', 'progress': 10});
      expect(running.startProgress, isNull);
      expect(ManagedTerminal.fromJson({..._terminalJson, 'state': 'starting', 'stage': 'cloning', 'progress': 400}).progress, 100);
    });

    test('tolerates a reply with no terminals key', () {
      final list = ManagedTerminals.fromJson({'available': false, 'reason': 'not windows'});
      expect(list.available, isFalse);
      expect(list.reason, 'not windows');
      expect(list.terminals, isEmpty);
    });

    test('AddAccountRequest.toJson matches the bridge schema field names', () {
      const request = AddAccountRequest(
        login: '1',
        server: 'S',
        password: 'p',
        preset: AccountPreset.ftmoChallenge,
        chartSymbol: 'XAUUSDm',
        chartPeriod: 'H1',
      );
      expect(request.toJson(), {
        'login': '1',
        'server': 'S',
        'password': 'p',
        'preset': 'FTMO_Challenge',
        'chartSymbol': 'XAUUSDm',
        'chartPeriod': 'H1',
      });
    });

    test('AddAccountRequest.toJson omits an empty chart symbol', () {
      const request = AddAccountRequest(login: '1', server: 'S', password: 'p', preset: AccountPreset.standardAccount);
      expect(request.toJson().containsKey('chartSymbol'), isFalse);
      expect(request.toJson().containsKey('chartPeriod'), isFalse);
    });

    test('validators mirror the bridge patterns', () {
      expect(AddAccountRequest.validateLogin('25049779'), isNull);
      expect(AddAccountRequest.validateLogin('../x'), isNotNull);
      expect(AddAccountRequest.validateServer('Broker Live (2)'), isNull);
      expect(AddAccountRequest.validateServer('a\nLogin=1'), isNotNull);
      // The server's address works too (bridge 1.45+), and only as host:port.
      expect(AddAccountRequest.validateServer('185.97.160.18:443'), isNull);
      expect(
        AddAccountRequest.validateServer(' access.broker.com:443 '),
        isNull,
      );
      expect(
        AddAccountRequest.validateServer('Broker Live:443'),
        'An address is host:port, e.g. 185.97.160.18:443',
      );
      expect(AddAccountRequest.validateServer('host:port'), isNotNull);
      expect(AddAccountRequest.validateServer('host:443\nLogin=1'), isNotNull);
      expect(AddAccountRequest.validateServer('a:b:443'), isNotNull);
      expect(AddAccountRequest.validatePassword('s3cret!'), isNull);
      expect(AddAccountRequest.validatePassword('a\nb'), isNotNull);
      expect(AddAccountRequest.validatePassword(''), isNotNull);
      expect(AddAccountRequest.validateChartSymbol(''), isNull);
      expect(AddAccountRequest.validateChartSymbol('XAU USD'), isNotNull);
    });

    test('ACK labels exist for the new commands', () {
      expect(humanAckLabel('ADD_ACCOUNT'), isNot(contains('ADD_ACCOUNT')));
      expect(humanAckLabel('RESTART_TERMINAL'), 'Terminal restarting');
    });
  });

  group('ManagedTerminalsNotifier', () {
    late _FakeWebSocketService service;
    late ManagedTerminalsNotifier notifier;

    setUp(() {
      service = _FakeWebSocketService();
      notifier = ManagedTerminalsNotifier(service);
    });

    tearDown(() async {
      notifier.dispose();
      await service.disposeFake();
    });

    group('submitAddAccount waits for the bridge', () {
      const request = AddAccountRequest(
        login: '25049779',
        server: 'Exness-MT5Real8',
        password: 'p',
        preset: AccountPreset.standardAccount,
      );
      BridgeBroadcastMessage status(Map<String, dynamic> fields) =>
          BridgeBroadcastMessage(type: MessageType.terminalStatus, payload: {..._terminalJson, ...fields}, timestamp: 2);

      test('started once the bridge reports the account starting', () async {
        final outcome = notifier.submitAddAccount(request);
        expect(service.adds.single.login, '25049779');
        service.emitMessage(status({'state': 'starting', 'stage': 'cloning', 'progress': 0}));
        expect(await outcome, isA<AddAccountStarted>());
      });

      test('a status about another login does not answer it', () async {
        final outcome = notifier.submitAddAccount(request, timeout: const Duration(milliseconds: 50));
        service.emitMessage(status({'login': '111', 'state': 'starting'}));
        expect(await outcome, isA<AddAccountNoAnswer>().having((o) => o.connectionLost, 'connectionLost', isFalse));
      });

      test('already there when the bridge reports it running, or only ACKs', () async {
        final running = notifier.submitAddAccount(request);
        service.emitMessage(status({'state': 'running'}));
        final outcome = await running;
        expect(outcome, isA<AddAccountAlreadyThere>());
        expect((outcome as AddAccountAlreadyThere).terminal!.state, ManagedTerminalState.running);

        // An EA this bridge didn't start: the bridge sends no status, only the ACK.
        final connected = notifier.submitAddAccount(request);
        service.emitMessage(const AckMessage(ackType: 'ADD_ACCOUNT', accountId: '25049779', timestamp: 3));
        expect(await connected, isA<AddAccountAlreadyThere>());
      });

      test('refused by a terminal-management ERROR for its login, with the bridge\'s reason', () async {
        final outcome = notifier.submitAddAccount(request);
        // Someone else's refusal is not this add's answer.
        service.emitMessage(const BridgeErrorMessage(
          code: 'TERMINAL_RATE_LIMITED',
          detail: 'slow down',
          accountId: '111',
          timestamp: 1,
        ));
        service.emitMessage(const BridgeErrorMessage(
          code: 'ACCOUNT_ALREADY_MANAGED',
          detail: 'Account 25049779 is already set up on this bridge on server Other, not Exness-MT5Real8.',
          accountId: '25049779',
          timestamp: 2,
        ));
        final result = await outcome;
        expect(result, isA<AddAccountRefused>());
        expect((result as AddAccountRefused).message, contains('server Other'));
      });

      test('refused by an envelope rejection, which carries no login', () async {
        final outcome = notifier.submitAddAccount(request);
        service.emitMessage(const BridgeErrorMessage(code: 'SIGNATURE_INVALID', detail: 'expired', timestamp: 1));
        expect(await outcome, isA<AddAccountRefused>());
      });

      test('refused when the first word is a failed status', () async {
        final outcome = notifier.submitAddAccount(request);
        service.emitMessage(status({'state': 'failed', 'lastError': 'Cloning the template failed'}));
        final result = await outcome;
        expect((result as AddAccountRefused).message, 'Cloning the template failed');
      });

      test('not sent without a connection, and unanswered if the connection drops', () async {
        service.connected = false;
        expect(await notifier.submitAddAccount(request), isA<AddAccountNotSent>());

        service.connected = true;
        final outcome = notifier.submitAddAccount(request);
        service.emitStatus(WebSocketConnectionStatus.reconnecting);
        expect(await outcome, isA<AddAccountNoAnswer>().having((o) => o.connectionLost, 'connectionLost', isTrue));
      });
    });

    test('dismissFailed drops a failed add, and only a failed one', () async {
      service.emitMessage(_list({'available': true, 'maxTerminals': 10, 'terminals': [_terminalJson]}));
      service.emitMessage(BridgeBroadcastMessage(
        type: MessageType.terminalStatus,
        payload: {..._terminalJson, 'login': '111', 'state': 'failed', 'lastError': 'No EA connected'},
        timestamp: 2,
      ));
      await Future<void>.delayed(Duration.zero);

      notifier.dismissFailed('25049779');
      notifier.dismissFailed('111');

      expect(notifier.state.terminals.keys, ['25049779']);
    });

    test('stop, start and delete send their commands', () {
      expect(notifier.stop('25049779'), isTrue);
      expect(notifier.start('25049779'), isTrue);
      expect(notifier.delete('25049779'), isTrue);
      expect(service.stops, ['25049779']);
      expect(service.starts, ['25049779']);
      expect(service.deletes, ['25049779']);
    });

    test('a removed TERMINAL_STATUS drops the entry', () async {
      service.emitMessage(_list({'available': true, 'maxTerminals': 10, 'terminals': [_terminalJson]}));
      await Future<void>.delayed(Duration.zero);
      service.emitMessage(BridgeBroadcastMessage(
        type: MessageType.terminalStatus,
        payload: {..._terminalJson, 'state': 'stopped', 'removed': true},
        timestamp: 5,
      ));
      await Future<void>.delayed(Duration.zero);
      expect(notifier.state.terminals, isEmpty);
    });

    test('availability is unknown until the bridge answers', () {
      expect(notifier.state.available, isNull);
    });

    test('asks for the list on every connect', () async {
      service.emitStatus(WebSocketConnectionStatus.connected);
      await Future<void>.delayed(Duration.zero);
      service.emitStatus(WebSocketConnectionStatus.reconnecting);
      service.emitStatus(WebSocketConnectionStatus.connected);
      await Future<void>.delayed(Duration.zero);
      expect(service.listCalls, 2);
    });

    test('a MANAGED_TERMINALS reply replaces the list', () async {
      service.emitMessage(_list({'available': true, 'maxTerminals': 10, 'terminals': [_terminalJson]}));
      await Future<void>.delayed(Duration.zero);
      expect(notifier.state.available, isTrue);
      expect(notifier.state.terminals.keys, ['25049779']);
    });

    test('a TERMINAL_STATUS push upserts one terminal', () async {
      service.emitMessage(_list({'available': true, 'maxTerminals': 10, 'terminals': [_terminalJson]}));
      service.emitMessage(BridgeBroadcastMessage(
        type: MessageType.terminalStatus,
        payload: {..._terminalJson, 'login': '111', 'state': 'starting'},
        timestamp: 2,
      ));
      service.emitMessage(BridgeBroadcastMessage(
        type: MessageType.terminalStatus,
        payload: {..._terminalJson, 'state': 'failed', 'lastError': 'No EA connected'},
        timestamp: 3,
      ));
      await Future<void>.delayed(Duration.zero);
      expect(notifier.state.terminals['111']!.state, ManagedTerminalState.starting);
      expect(notifier.state.terminals['25049779']!.state, ManagedTerminalState.failed);
      expect(notifier.state.terminals['25049779']!.lastError, 'No EA connected');
    });

    test('a provisioning ERROR is recorded, and PROVISIONING_UNAVAILABLE hides the feature', () async {
      service.emitMessage(_list({'available': true, 'maxTerminals': 10, 'terminals': []}));
      service.emitMessage(const BridgeErrorMessage(
        code: 'PROVISIONING_UNAVAILABLE',
        detail: 'TERMINAL_TEMPLATE_DIR is not set',
        timestamp: 1,
      ));
      await Future<void>.delayed(Duration.zero);
      expect(notifier.state.available, isFalse);
      expect(notifier.state.lastError, 'TERMINAL_TEMPLATE_DIR is not set');
    });

    test('ignores unrelated errors', () async {
      service.emitMessage(const BridgeErrorMessage(code: 'DRAWDOWN_LIMIT_EXCEEDED', timestamp: 1));
      await Future<void>.delayed(Duration.zero);
      expect(notifier.state.lastError, isNull);
    });

    test('addAccount and restart pass through, and report a dead connection', () {
      const request = AddAccountRequest(login: '1', server: 'S', password: 'p', preset: AccountPreset.standardAccount);
      expect(notifier.addAccount(request), isTrue);
      expect(notifier.restart('1', password: 'new'), isTrue);
      expect(service.adds.single.login, '1');
      expect(service.restarts.single, (login: '1', password: 'new'));
      service.connected = false;
      expect(notifier.addAccount(request), isFalse);
    });
  });

  group('ManagedTerminalsSection', () {
    late _FakeWebSocketService service;

    setUp(() => service = _FakeWebSocketService());
    tearDown(() async => service.disposeFake());

    Future<void> pump(WidgetTester tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [webSocketServiceProvider.overrideWithValue(service)],
          child: const MaterialApp(home: Scaffold(body: SingleChildScrollView(child: ManagedTerminalsSection()))),
        ),
      );
    }

    testWidgets('renders nothing until the bridge says it can provision', (tester) async {
      await pump(tester);
      expect(find.byKey(const ValueKey('add-account-button')), findsNothing);

      service.emitMessage(_list({'available': false, 'reason': 'not windows', 'maxTerminals': 0}));
      await tester.pump();
      expect(find.byKey(const ValueKey('add-account-button')), findsNothing);
    });

    testWidgets('shows Add account and the managed terminals once available', (tester) async {
      await pump(tester);
      service.emitMessage(_list({'available': true, 'maxTerminals': 10, 'terminals': [_terminalJson]}));
      await tester.pump();
      expect(find.byKey(const ValueKey('add-account-button')), findsOneWidget);
      expect(find.byKey(const ValueKey('managed-terminal-25049779')), findsOneWidget);
      expect(find.textContaining('Running'), findsOneWidget);
    });

    testWidgets('a starting terminal shows its step and progress, which go away once running', (tester) async {
      await pump(tester);
      service.emitMessage(_list({'available': true, 'maxTerminals': 10, 'terminals': []}));
      service.emitMessage(BridgeBroadcastMessage(
        type: MessageType.terminalStatus,
        payload: {..._terminalJson, 'state': 'starting', 'stage': 'cloning', 'progress': 40},
        timestamp: 2,
      ));
      await tester.pump();
      expect(find.text('Copying terminal… 40% · Step 1 of 4'), findsOneWidget);
      expect(find.byKey(const ValueKey('managed-terminal-progress-25049779')), findsOneWidget);

      service.emitMessage(BridgeBroadcastMessage(
        type: MessageType.terminalStatus,
        payload: {..._terminalJson, 'state': 'starting', 'stage': 'logging_in'},
        timestamp: 3,
      ));
      await tester.pump();
      expect(find.text('Logging in… · Step 4 of 4'), findsOneWidget);

      service.emitMessage(BridgeBroadcastMessage(
        type: MessageType.terminalStatus,
        payload: _terminalJson,
        timestamp: 4,
      ));
      await tester.pump();
      expect(find.byKey(const ValueKey('managed-terminal-progress-25049779')), findsNothing);
      expect(find.textContaining('Running'), findsOneWidget);
    });

    testWidgets('Restart confirms first, and only sends on confirm', (tester) async {
      await pump(tester);
      service.emitMessage(_list({'available': true, 'maxTerminals': 10, 'terminals': [_terminalJson]}));
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('managed-terminal-menu-25049779')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Restart terminal'));
      await tester.pumpAndSettle();
      expect(find.text('Restart terminal?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(service.restarts, isEmpty);

      await tester.tap(find.byKey(const ValueKey('managed-terminal-menu-25049779')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Restart terminal'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Restart'));
      await tester.pumpAndSettle();
      expect(service.restarts.single, (login: '25049779', password: null));
    });

    testWidgets('Power off confirms first, then sends STOP_TERMINAL; a standby terminal offers Power on', (tester) async {
      await pump(tester);
      service.emitMessage(_list({'available': true, 'maxTerminals': 10, 'terminals': [_terminalJson]}));
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('managed-terminal-menu-25049779')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Power off (standby)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(service.stops, isEmpty);

      await tester.tap(find.byKey(const ValueKey('managed-terminal-menu-25049779')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Power off (standby)'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Power off'));
      await tester.pumpAndSettle();
      expect(service.stops, ['25049779']);

      service.emitMessage(BridgeBroadcastMessage(
        type: MessageType.terminalStatus,
        payload: {..._terminalJson, 'state': 'stopped', 'standby': true},
        timestamp: 6,
      ));
      // The stream delivers in a microtask that runs after this frame's build,
      // so a single pump() still shows the previous state.
      await tester.pumpAndSettle();
      expect(find.textContaining('Standby'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('managed-terminal-menu-25049779')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Power on'));
      await tester.pumpAndSettle();
      expect(service.starts, ['25049779']);
    });

    testWidgets('the Add account form validates before sending, then sends and closes', (tester) async {
      // Tall enough for the whole form, so every field and the submit
      // button are on screen without scrolling.
      tester.view.physicalSize = const Size(800, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pump(tester);
      service.emitMessage(_list({'available': true, 'maxTerminals': 10, 'terminals': []}));
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('add-account-button')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('add-account-submit')));
      await tester.pumpAndSettle();
      expect(service.adds, isEmpty);
      expect(find.text('Enter the MT5 login number'), findsOneWidget);

      await tester.enterText(find.byKey(const ValueKey('add-account-login')), '25049779');
      await tester.enterText(find.byKey(const ValueKey('add-account-server')), 'Exness-MT5Real8');
      await tester.enterText(find.byKey(const ValueKey('add-account-password')), 'hunter2!');
      await tester.tap(find.byKey(const ValueKey('add-account-submit')));
      await tester.pump();

      final sent = service.adds.single;
      expect(sent.login, '25049779');
      expect(sent.server, 'Exness-MT5Real8');
      expect(sent.password, 'hunter2!');
      expect(sent.preset, AccountPreset.standardAccount);
      // Waiting for the bridge: locked, so a second tap cannot send it twice.
      expect(find.text('Adding…'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('add-account-submit')));
      await tester.pump();
      expect(service.adds, hasLength(1));

      // The bridge takes it on: the form closes and says what happens next.
      service.emitMessage(BridgeBroadcastMessage(
        type: MessageType.terminalStatus,
        payload: {..._terminalJson, 'state': 'starting', 'stage': 'cloning', 'progress': 0},
        timestamp: 2,
      ));
      // Bounded: the now-starting row's spinner never lets pumpAndSettle settle.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byKey(const ValueKey('add-account-submit')), findsNothing);
      expect(find.textContaining('Adding 25049779'), findsOneWidget);
      expect(find.byKey(const ValueKey('managed-terminal-25049779')), findsOneWidget);
    });

    testWidgets('a refused add keeps the form open, with the reason and everything typed', (tester) async {
      tester.view.physicalSize = const Size(800, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pump(tester);
      service.emitMessage(_list({'available': true, 'maxTerminals': 10, 'terminals': []}));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('add-account-button')));
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(const ValueKey('add-account-login')), '25049779');
      await tester.enterText(find.byKey(const ValueKey('add-account-server')), 'Exness-MT5Real8');
      await tester.enterText(find.byKey(const ValueKey('add-account-password')), 'hunter2!');
      await tester.tap(find.byKey(const ValueKey('add-account-submit')));
      await tester.pump();
      service.emitMessage(const BridgeErrorMessage(
        code: 'TERMINAL_LIMIT_REACHED',
        detail: 'This bridge already manages 10 accounts (MAX_MANAGED_TERMINALS).',
        accountId: '25049779',
        timestamp: 3,
      ));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('add-account-error')), findsOneWidget);
      expect(find.textContaining('already manages 10 accounts'), findsWidgets);
      EditableText field(String key) => tester.widget<EditableText>(
            find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(EditableText)),
          );
      expect(field('add-account-login').controller.text, '25049779');
      expect(field('add-account-server').controller.text, 'Exness-MT5Real8');
      expect(field('add-account-password').controller.text, 'hunter2!');

      // Unlocked again: the corrected form can be sent.
      await tester.tap(find.byKey(const ValueKey('add-account-submit')));
      await tester.pump();
      expect(service.adds, hasLength(2));
    });

    testWidgets('the Add account form says nothing about how the password is stored or secured', (tester) async {
      tester.view.physicalSize = const Size(800, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pump(tester);
      service.emitMessage(_list({'available': true, 'maxTerminals': 10, 'terminals': []}));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('add-account-button')));
      await tester.pumpAndSettle();

      // Notes like that are for the VPS operator (the bridge's log), not for
      // the person adding an account.
      final note = RegExp(r'\b(stored|saved|kept|encrypted|secure|securely|plaintext)\b', caseSensitive: false);
      final form = find.byType(AddAccountScreen);
      expect(form, findsOneWidget);
      expect(find.descendant(of: form, matching: find.textContaining(note)), findsNothing);
      // Only the note is gone: the form still says what Add does, and has its fields.
      expect(find.textContaining('starts a new MetaTrader 5 terminal'), findsOneWidget);
      expect(find.byKey(const ValueKey('add-account-password')), findsOneWidget);
    });

    testWidgets('a failed add offers Try again with the form filled in, and Dismiss', (tester) async {
      tester.view.physicalSize = const Size(800, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pump(tester);
      service.emitMessage(_list({'available': true, 'maxTerminals': 10, 'terminals': []}));
      service.emitMessage(BridgeBroadcastMessage(
        type: MessageType.terminalStatus,
        payload: {
          ..._terminalJson,
          'preset': 'FTMO_Challenge',
          'state': 'failed',
          'lastError': 'The terminal could not log in',
        },
        timestamp: 2,
      ));
      await tester.pumpAndSettle();
      expect(find.text('The terminal could not log in'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('managed-terminal-menu-25049779')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Try again…'));
      await tester.pumpAndSettle();
      EditableText field(String key) => tester.widget<EditableText>(
            find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(EditableText)),
          );
      expect(field('add-account-login').controller.text, '25049779');
      expect(field('add-account-server').controller.text, 'Exness-MT5Real8');
      expect(field('add-account-password').controller.text, isEmpty);
      expect(find.text(AccountPreset.ftmoChallenge.label), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('managed-terminal-menu-25049779')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Dismiss'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('managed-terminal-25049779')), findsNothing);
    });

    testWidgets('Restart with password says what is wrong instead of ignoring the tap', (tester) async {
      await pump(tester);
      service.emitMessage(_list({'available': true, 'maxTerminals': 10, 'terminals': [_terminalJson]}));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('managed-terminal-menu-25049779')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Restart with password…'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
      await tester.pumpAndSettle();

      expect(find.text('Enter the account password'), findsOneWidget);
      expect(service.restarts, isEmpty);
    });

    testWidgets('Add account fields use the full text keyboard; login stays digits-only', (tester) async {
      tester.view.physicalSize = const Size(800, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pump(tester);
      service.emitMessage(_list({'available': true, 'maxTerminals': 10, 'terminals': []}));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('add-account-button')));
      await tester.pumpAndSettle();

      EditableText editable(String key) => tester.widget<EditableText>(
            find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(EditableText)),
          );

      expect(editable('add-account-login').keyboardType, TextInputType.text);
      expect(editable('add-account-server').keyboardType, TextInputType.text);
      expect(editable('add-account-server').autocorrect, isTrue);

      await tester.enterText(find.byKey(const ValueKey('add-account-login')), '25ab49');
      expect(editable('add-account-login').controller.text, '2549');
    });
  });
}
