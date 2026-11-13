import 'package:android_app/core/demo/demo_mode.dart';
import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('demo frames parse through the real inbound parser', () {
    final account = BridgeInboundMessage.fromJson(demoAccountInfoFrame(1000));
    final tick = BridgeInboundMessage.fromJson(demoTickFrame(1000, 0));
    expect(account, isA<BridgeBroadcastMessage>());
    expect((account as BridgeBroadcastMessage).type, MessageType.accountInfo);
    expect(account.accountId, kDemoAccountId);
    expect((tick as BridgeBroadcastMessage).type, MessageType.tick);
  });

  test('demo tick is deterministic and has bid below ask', () {
    final a = demoTickFrame(1, 5)['payload'] as Map;
    final b = demoTickFrame(2, 5)['payload'] as Map;
    expect(a['bid'], b['bid']);
    expect(a['bid'] as double, lessThan(a['ask'] as double));
  });

  test('demo mode is off by default', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    expect(container.read(demoModeProvider), isFalse);
  });

  test('the demo service refuses every send, so nothing can reach a bridge', () {
    final demo = DemoWebSocketService();
    addTearDown(demo.dispose);
    expect(demo.sendEnableAutoStrategy(), isFalse);
    expect(demo.sendExecuteOrder(const <String, Object?>{}), isFalse);
    expect(demo.status.name, 'connected');
  });
}
