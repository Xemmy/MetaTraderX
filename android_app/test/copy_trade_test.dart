import 'dart:async';

import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/copy_trade.dart';
import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/state/copy_batch.dart';
import 'package:android_app/features/dashboard/state/dashboard_notifier.dart';
import 'package:flutter_test/flutter_test.dart';

/// Copy trading: an order placed on the selected account is also sent to the
/// accounts the trader ticked, one signed envelope each, at a size planned
/// per account. These tests pin the sizing rules (the part that costs money
/// when wrong) and the fan-out.
void main() {
  CopyTradeSettings settingsWith(Map<String, CopyTarget> targets, {bool enabled = true}) =>
      CopyTradeSettings(enabled: enabled, targets: targets);

  const src = CopyAccount(accountId: '100', label: 'Src', equity: 10000, currency: 'USD', broker: 'BrokerA');
  const small = CopyAccount(accountId: '200', label: 'Small', equity: 5000, currency: 'USD', broker: 'BrokerA');
  const other = CopyAccount(accountId: '300', label: 'Other', equity: 20000, currency: 'USD', broker: 'BrokerB');

  group('buildCopyLegs', () {
    test('copying off plans nothing', () {
      final plan = buildCopyLegs(
        settings: settingsWith({'200': const CopyTarget(accountId: '200', included: true)}, enabled: false),
        sourceAccountId: '100',
        accounts: const [src, small],
        sourceVolume: 0.10,
      );
      expect(plan.isEmpty, isTrue);
    });

    test('equity-proportional: a half-size account gets half the lots', () {
      final plan = buildCopyLegs(
        settings: settingsWith({'200': const CopyTarget(accountId: '200', included: true)}),
        sourceAccountId: '100',
        accounts: const [src, small],
        sourceVolume: 0.10,
      );
      expect(plan.sendable.single.volume, 0.05);
    });

    test('the multiplier scales on top', () {
      final plan = buildCopyLegs(
        settings: settingsWith({'200': const CopyTarget(accountId: '200', included: true, multiplier: 2)}),
        sourceAccountId: '100',
        accounts: const [src, small],
        sourceVolume: 0.10,
      );
      expect(plan.sendable.single.volume, 0.10);
    });

    test('same lot x multiplier ignores account size', () {
      final plan = buildCopyLegs(
        settings: settingsWith({
          '200': const CopyTarget(accountId: '200', included: true, sizing: CopySizing.sameLot, multiplier: 1.5),
        }),
        sourceAccountId: '100',
        accounts: const [src, small],
        sourceVolume: 0.20,
      );
      expect(plan.sendable.single.volume, 0.30);
    });

    test('fixed lot sends the fixed lot', () {
      final plan = buildCopyLegs(
        settings: settingsWith({
          '200': const CopyTarget(accountId: '200', included: true, sizing: CopySizing.fixedLot, fixedLot: 0.07),
        }),
        sourceAccountId: '100',
        accounts: const [src, small],
        sourceVolume: 1.0,
      );
      expect(plan.sendable.single.volume, 0.07);
    });

    test('lots are floored to 0.01, never rounded up into more risk', () {
      final plan = buildCopyLegs(
        settings: settingsWith({'200': const CopyTarget(accountId: '200', included: true)}),
        sourceAccountId: '100',
        accounts: const [src, small],
        sourceVolume: 0.13, // x0.5 = 0.065
      );
      expect(plan.sendable.single.volume, 0.06);
    });

    test('a copy that works out below 0.01 lot is skipped with a reason', () {
      final plan = buildCopyLegs(
        settings: settingsWith({'200': const CopyTarget(accountId: '200', included: true)}),
        sourceAccountId: '100',
        accounts: const [src, small],
        sourceVolume: 0.01,
      );
      expect(plan.sendable, isEmpty);
      expect(plan.skipped.single.skipReason, contains('below 0.01'));
    });

    test('never scales by equity across currencies (a cent account would size x100)', () {
      const cent = CopyAccount(accountId: '400', label: 'Cent', equity: 500000, currency: 'USC', broker: 'BrokerA');
      final plan = buildCopyLegs(
        settings: settingsWith({'400': const CopyTarget(accountId: '400', included: true)}),
        sourceAccountId: '100',
        accounts: const [src, cent],
        sourceVolume: 0.10,
      );
      expect(plan.sendable.single.volume, 0.10);
      expect(plan.sendable.single.note, contains('Different account currency'));
    });

    test('skips an account that has gone quiet', () {
      const stale = CopyAccount(accountId: '200', label: 'Small', equity: 5000, currency: 'USD', stale: true);
      final plan = buildCopyLegs(
        settings: settingsWith({'200': const CopyTarget(accountId: '200', included: true)}),
        sourceAccountId: '100',
        accounts: const [src, stale],
        sourceVolume: 0.10,
      );
      expect(plan.sendable, isEmpty);
      expect(plan.skipped.single.skipReason, contains('offline'));
    });

    test('never copies to a second EA instance on the SAME login (it would open twice)', () {
      const sameLogin = CopyAccount(accountId: '100:Grid', label: 'Src grid', equity: 10000, currency: 'USD');
      const a = CopyAccount(accountId: '200:A', label: 'A', equity: 5000, currency: 'USD');
      const b = CopyAccount(accountId: '200:B', label: 'B', equity: 5000, currency: 'USD');
      final plan = buildCopyLegs(
        settings: settingsWith({
          '100:Grid': const CopyTarget(accountId: '100:Grid', included: true),
          '200:A': const CopyTarget(accountId: '200:A', included: true),
          '200:B': const CopyTarget(accountId: '200:B', included: true),
        }),
        sourceAccountId: '100',
        accounts: const [src, sameLogin, a, b],
        sourceVolume: 0.10,
      );
      expect(plan.sendable.map((l) => l.accountId), ['200:A']);
      expect(plan.skipped.length, 2);
    });

    test('only an account on a different broker re-anchors its stops, and only with a reference price', () {
      final targets = {
        '200': const CopyTarget(accountId: '200', included: true),
        '300': const CopyTarget(accountId: '300', included: true),
      };
      final withPrice = buildCopyLegs(
        settings: settingsWith(targets),
        sourceAccountId: '100',
        accounts: const [src, small, other],
        sourceVolume: 0.10,
        hasReferencePrice: true,
      );
      expect({for (final l in withPrice.sendable) l.accountId: l.reanchorStops}, {'200': false, '300': true});

      final noPrice = buildCopyLegs(
        settings: settingsWith(targets),
        sourceAccountId: '100',
        accounts: const [src, small, other],
        sourceVolume: 0.10,
      );
      expect(noPrice.sendable.every((l) => !l.reanchorStops), isTrue);
    });

    test('a deploy scales its Risk % by the multiplier, capped at the maximum', () {
      final plan = buildCopyLegs(
        settings: settingsWith({
          '200': const CopyTarget(accountId: '200', included: true, multiplier: 0.5),
          '300': const CopyTarget(accountId: '300', included: true, multiplier: 5),
        }),
        sourceAccountId: '100',
        accounts: const [src, small, other],
        sourceRiskPercent: 6,
        maxRiskPercent: 20,
      );
      expect({for (final l in plan.sendable) l.accountId: l.riskPercent}, {'200': 3.0, '300': 20.0});
    });
  });

  group('CopyTradeSettings JSON', () {
    test('round-trips', () {
      final settings = CopyTradeSettings(
        enabled: true,
        matchStopsAcrossBrokers: false,
        targets: {
          '200': const CopyTarget(accountId: '200', included: true, sizing: CopySizing.fixedLot, fixedLot: 0.3),
        },
      );
      final back = CopyTradeSettings.fromJson(settings.toJson());
      expect(back.enabled, isTrue);
      expect(back.matchStopsAcrossBrokers, isFalse);
      expect(back.targetFor('200'), settings.targetFor('200'));
    });

    test('garbage reads as copying OFF', () {
      expect(CopyTradeSettings.fromJson('nonsense').enabled, isFalse);
      expect(CopyTradeSettings.fromJson({'enabled': 'yes'}).enabled, isFalse);
    });

    test('an out-of-range multiplier is clamped on load', () {
      final t = CopyTarget.fromJson('200', {'included': true, 'multiplier': 99});
      expect(t.multiplier, CopyTarget.maxMultiplier);
    });
  });

  group('DashboardNotifier copy fan-out', () {
    late _FakeWebSocketService ws;
    late DashboardNotifier notifier;

    setUp(() async {
      ws = _FakeWebSocketService();
      notifier = DashboardNotifier(ws);
      for (final id in ['100', '200']) {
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
      }
      await Future<void>.delayed(Duration.zero);
      notifier.selectAccount('100');
    });

    tearDown(() async {
      notifier.dispose();
      await ws.disposeFake();
    });

    CopyPlan planFor(String id, double volume) => CopyPlan([CopyLeg(accountId: id, label: id, volume: volume)]);

    test(
      'sends one envelope per account, each routed by accountId with its own orderId and size -- never a broadcast',
      () {
        final orderId = notifier.submitOrder(
          symbol: 'EURUSD',
          side: OrderSide.buy,
          volume: 0.10,
          stopLoss: 1.08,
          copy: planFor('200', 0.05),
        );
        expect(orderId, isNotNull);
        expect(ws.orders.length, 2);
        expect(ws.orders.map((o) => o.accountId), ['100', '200']);
        expect(ws.orders.every((o) => !o.broadcast), isTrue);
        expect(ws.orders[0].payload['volume'], 0.10);
        expect(ws.orders[1].payload['volume'], 0.05);
        expect(ws.orders[0].payload['orderId'], isNot(ws.orders[1].payload['orderId']));
      },
    );

    test('the batch reports ONE summary once every leg has been acknowledged', () async {
      notifier.submitOrder(
        symbol: 'EURUSD',
        side: OrderSide.buy,
        volume: 0.10,
        stopLoss: 1.08,
        copy: planFor('200', 0.05),
      );
      expect(notifier.state.lastOrderFeedback, isNull);

      for (final o in ws.orders) {
        ws.emitMessage(
          AckMessage(
            ackType: 'EXECUTE_ORDER',
            orderId: o.payload['orderId'] as String,
            accountId: o.accountId,
            timestamp: 0,
          ),
        );
      }
      await Future<void>.delayed(Duration.zero);

      final feedback = notifier.state.lastOrderFeedback!;
      expect(feedback.success, isTrue);
      expect(feedback.copyBatchId, isNotNull);
      expect(feedback.message, contains('all 2 accounts'));
      final batch = notifier.state.copyBatch(feedback.copyBatchId!)!;
      expect(batch.legs.every((l) => l.state == CopyLegState.delivered), isTrue);
    });

    test('a guard refusing one leg is reported against that account, not as a separate toast', () async {
      notifier.submitOrder(
        symbol: 'EURUSD',
        side: OrderSide.buy,
        volume: 0.10,
        stopLoss: 1.08,
        copy: planFor('200', 0.05),
      );
      final source = ws.orders[0];
      final leg = ws.orders[1];
      ws.emitMessage(
        AckMessage(
          ackType: 'EXECUTE_ORDER',
          orderId: source.payload['orderId'] as String,
          accountId: '100',
          timestamp: 0,
        ),
      );
      ws.emitMessage(
        BridgeErrorMessage(
          code: 'DRAWDOWN_LIMIT_EXCEEDED',
          detail: 'too deep',
          orderId: leg.payload['orderId'] as String,
          accountId: '200',
          timestamp: 0,
        ),
      );
      await Future<void>.delayed(Duration.zero);

      final feedback = notifier.state.lastOrderFeedback!;
      expect(feedback.success, isFalse);
      expect(feedback.message, contains('1 of 2'));
      final batch = notifier.state.copyBatch(feedback.copyBatchId!)!;
      expect(batch.legs.firstWhere((l) => l.accountId == '200').state, CopyLegState.failed);
    });

    test('a skipped account is listed in the batch but never sent', () {
      notifier.submitOrder(
        symbol: 'EURUSD',
        side: OrderSide.buy,
        volume: 0.10,
        stopLoss: 1.08,
        copy: const CopyPlan([CopyLeg(accountId: '200', label: '200', skipReason: 'offline')]),
      );
      expect(ws.orders.length, 1);
      expect(notifier.state.copyBatches.single.legs.last.state, CopyLegState.skipped);
    });

    test('re-anchoring is only requested when there is a reference price to shift from', () {
      notifier.submitOrder(
        symbol: 'EURUSD',
        side: OrderSide.buy,
        volume: 0.10,
        stopLoss: 1.08,
        copy: const CopyPlan([CopyLeg(accountId: '200', label: '200', volume: 0.1, reanchorStops: true)]),
      );
      expect(ws.orders[1].payload.containsKey('reanchorStops'), isFalse);

      ws.orders.clear();
      notifier.submitOrder(
        symbol: 'EURUSD',
        side: OrderSide.buy,
        volume: 0.10,
        stopLoss: 1.08,
        price: 1.10,
        copy: const CopyPlan([CopyLeg(accountId: '200', label: '200', volume: 0.1, reanchorStops: true)]),
      );
      expect(ws.orders[1].payload['reanchorStops'], isTrue);
      expect(ws.orders[1].payload['price'], 1.10);
    });

    test('a grid copy scales only the Risk % and gets its own deployId', () {
      notifier.deployStrategyXGrid(
        symbol: 'EURUSD',
        direction: OrderSide.buy,
        rangeStart: 1.09,
        rangeEnd: 1.10,
        gridLevels: 3,
        outerSL: 1.08,
        totalRiskPercent: 2,
        lotWeights: [50, 30, 20],
        copy: const CopyPlan([CopyLeg(accountId: '200', label: '200', riskPercent: 1)]),
      );
      expect(ws.grids.length, 2);
      expect(ws.grids[1].accountId, '200');
      expect(ws.grids[1].payload['totalRiskPercent'], 1);
      expect(ws.grids[1].payload['lotWeights'], [50, 30, 20]);
      expect(ws.grids[1].payload['deployId'], isNot(ws.grids[0].payload['deployId']));
    });
  });
}

class _Sent {
  _Sent(this.payload, this.accountId, this.broadcast);
  final Map<String, Object?> payload;
  final String? accountId;
  final bool broadcast;
}

class _FakeWebSocketService extends WebSocketService {
  final _status = StreamController<WebSocketConnectionStatus>.broadcast();
  final _msgs = StreamController<BridgeInboundMessage>.broadcast();
  final _err = StreamController<String?>.broadcast();
  final _latency = StreamController<int>.broadcast();

  final List<_Sent> orders = [];
  final List<_Sent> grids = [];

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
  bool sendExecuteOrder(Map<String, Object?> payloadJson, {String? accountId, bool broadcast = false}) {
    orders.add(_Sent(payloadJson, accountId, broadcast));
    return true;
  }

  @override
  bool sendDeployStrategyX(Map<String, Object?> payloadJson, {String? accountId, bool broadcast = false}) {
    grids.add(_Sent(payloadJson, accountId, broadcast));
    return true;
  }

  @override
  bool sendSubscribeSymbols(List<String> symbols, {String? accountId}) => true;

  Future<void> disposeFake() async {
    await _status.close();
    await _msgs.close();
    await _err.close();
    await _latency.close();
  }
}
