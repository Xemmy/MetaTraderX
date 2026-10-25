import 'dart:async';

import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/core/settings/default_account_repository.dart';
import 'package:android_app/features/dashboard/state/dashboard_notifier.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('DefaultAccountRepository', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('is null until one is saved, then round-trips and clears', () async {
      final repo = DefaultAccountRepository();
      expect(await repo.load(), isNull);
      await repo.save('100:Server');
      expect(await repo.load(), '100:Server');
      await repo.save(null);
      expect(await repo.load(), isNull);
    });
  });

  group('DefaultAccountNotifier', () {
    setUp(() => SharedPreferences.setMockInitialValues({'default_account_id': '200'}));

    test('loads the persisted default and toggles it off', () async {
      final notifier = DefaultAccountNotifier(DefaultAccountRepository());
      await Future<void>.delayed(Duration.zero);
      expect(notifier.state, '200');
      notifier.toggle('200');
      expect(notifier.state, isNull);
      notifier.toggle('100');
      expect(notifier.state, '100');
      notifier.dispose();
    });
  });

  group('DashboardNotifier default account', () {
    late _FakeWebSocketService ws;
    late DashboardNotifier notifier;

    setUp(() {
      ws = _FakeWebSocketService();
      notifier = DashboardNotifier(ws);
    });

    tearDown(() async {
      notifier.dispose();
      await ws.disposeFake();
    });

    Future<void> connect(String id) async {
      ws.emitMessage(
        BridgeBroadcastMessage(
          type: MessageType.accountInfo,
          accountId: id,
          timestamp: 0,
          payload: {
            'broker': 'BrokerA',
            'accountId': id,
            'balance': 10000,
            'equity': 10000,
            'currency': 'USD',
            'leverage': 100,
            'server': 's',
          },
        ),
      );
      await Future<void>.delayed(Duration.zero);
    }

    test('without a default, the first account seen is selected', () async {
      await connect('100');
      await connect('200');
      expect(notifier.state.selectedAccountId, '100');
    });

    test('the default wins even when another account connects first', () async {
      notifier.setDefaultAccount('200');
      await connect('100');
      expect(notifier.state.selectedAccountId, '100');
      await connect('200');
      expect(notifier.state.selectedAccountId, '200');
    });

    test('a default set after accounts connected is applied immediately', () async {
      await connect('100');
      await connect('200');
      notifier.setDefaultAccount('200');
      expect(notifier.state.selectedAccountId, '200');
    });

    test('an explicit pick this session is not overridden by the default', () async {
      notifier.setDefaultAccount('200');
      await connect('100');
      notifier.selectAccount('100');
      await connect('200');
      expect(notifier.state.selectedAccountId, '100');
    });

    test('a default that never connects leaves the fallback selection alone', () async {
      notifier.setDefaultAccount('999');
      await connect('100');
      expect(notifier.state.selectedAccountId, '100');
    });
  });
}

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

  void emitMessage(BridgeInboundMessage message) => _msgs.add(message);

  @override
  bool sendSubscribeSymbols(List<String> symbols, {String? accountId}) => true;

  Future<void> disposeFake() async {
    await _status.close();
    await _msgs.close();
    await _err.close();
    await _latency.close();
  }
}
