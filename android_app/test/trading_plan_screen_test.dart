import 'dart:async';

import 'package:android_app/core/demo/demo_mode.dart';
import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/execution/screens/command_bar_screen.dart';
import 'package:android_app/features/plan/screens/trading_plan_screen.dart';
import 'package:android_app/features/plan/state/trading_plan_provider.dart';
import 'package:android_app/features/plan/widgets/plan_status_strip.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeWebSocketService extends WebSocketService {
  final _status = StreamController<WebSocketConnectionStatus>.broadcast();
  final _msgs = StreamController<BridgeInboundMessage>.broadcast();
  final _err = StreamController<String?>.broadcast();
  final _latency = StreamController<int>.broadcast();

  final List<({Map<String, Object?> plan, String accountId})> sent = [];
  bool accept = true;

  @override
  Stream<WebSocketConnectionStatus> get statusStream => _status.stream;
  @override
  Stream<BridgeInboundMessage> get messages => _msgs.stream;
  @override
  Stream<String?> get errorStream => _err.stream;
  @override
  Stream<int> get latencyStream => _latency.stream;

  @override
  bool sendSetTradingPlan(Map<String, Object?> plan, {required String accountId}) {
    if (!accept) return false;
    sent.add((plan: plan, accountId: accountId));
    return true;
  }

  void emit(Map<String, Object?> frame) => _msgs.add(BridgeInboundMessage.fromJson(frame));

  Future<void> disposeFake() async {
    await _status.close();
    await _msgs.close();
    await _err.close();
    await _latency.close();
  }
}

/// The demo plan frame with parts of its payload replaced.
Map<String, Object?> _planFrame(int now, {Object? lock, Object? pending, Map<String, Object?>? rules, int? entries}) {
  final frame = demoTradingPlanFrame(now);
  final payload = Map<String, Object?>.from(frame['payload']! as Map);
  final day = Map<String, Object?>.from(payload['day']! as Map);
  if (entries != null) day['entries'] = entries;
  payload['day'] = day;
  payload['lock'] = lock;
  payload['pending'] = pending;
  if (rules != null) {
    payload['plan'] = {...Map<String, Object?>.from(payload['plan']! as Map), 'rules': rules};
  }
  return {...frame, 'payload': payload};
}

void main() {
  late _FakeWebSocketService fake;
  late ProviderContainer container;
  final now = DateTime.now().millisecondsSinceEpoch;

  var disposed = false;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    fake = _FakeWebSocketService();
    disposed = false;
    container = ProviderContainer(overrides: [webSocketServiceProvider.overrideWithValue(fake)]);
  });

  tearDown(() async {
    if (!disposed) container.dispose();
    await fake.disposeFake();
  });

  /// A widget test that disposes the container before it ends:
  /// DashboardNotifier runs a periodic watchdog, and a test that finishes
  /// with a timer still pending fails.
  void planTest(String description, Future<void> Function(WidgetTester tester) body) {
    testWidgets(description, (tester) async {
      await body(tester);
      disposed = true;
      container.dispose();
    });
  }

  Future<void> pump(WidgetTester tester, Widget child, {double textScale = 1}) async {
    tester.view.physicalSize = const Size(1080, 5200);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(size: const Size(540, 2600), textScaler: TextScaler.linear(textScale)),
            child: child,
          ),
        ),
      ),
    );
    // Both notifiers listen to the socket from the moment they are built,
    // which must be before the first frame is emitted.
    container.read(dashboardProvider);
    container.read(tradingPlanProvider);
    await tester.pump();
  }

  /// An account is connected and selected; [plan] is its plan frame.
  Future<void> connect(WidgetTester tester, {Map<String, Object?>? plan, double equity = 10000}) async {
    fake.emit(demoAccountInfoFrame(now, equity: equity));
    if (plan != null) fake.emit(plan);
    await tester.pump();
    await tester.pump();
  }

  group('TradingPlanScreen', () {
    planTest('asks for an account when none is connected', (tester) async {
      await pump(tester, const TradingPlanScreen());
      expect(find.textContaining('Connect an account first'), findsOneWidget);
      expect(find.byKey(const Key('plan-save')), findsNothing);
    });

    planTest('loads the plan in force into the fields', (tester) async {
      await pump(tester, const TradingPlanScreen());
      await connect(tester, plan: _planFrame(now));
      TextField field(String key) => tester.widget<TextField>(find.byKey(Key(key)));
      expect(field('plan-daily-loss').controller!.text, '2');
      expect(field('plan-max-entries').controller!.text, '5');
      expect(field('plan-cooldown-losses').controller!.text, '2');
      expect(field('plan-cooldown-minutes').controller!.text, '30');
      expect(field('plan-weekly-loss').controller!.text, '');
    });

    planTest('saves the whole plan for the selected account, keeping its day boundary', (tester) async {
      await pump(tester, const TradingPlanScreen());
      await connect(tester, plan: _planFrame(now));
      await tester.enterText(find.byKey(const Key('plan-daily-loss')), '1,5');
      await tester.enterText(find.byKey(const Key('plan-risk-per-order')), '1');
      await tester.tap(find.byKey(const Key('plan-save')));
      await tester.pump();
      expect(fake.sent, hasLength(1));
      expect(fake.sent.single.accountId, kDemoAccountId);
      expect(fake.sent.single.plan, {
        'rules': {
          'dailyLossLimitPercent': 1.5,
          'maxEntriesPerDay': 5,
          'cooldown': {'afterLosses': 2, 'minutes': 30},
          'maxRiskPerOrderPercent': 1.0,
        },
        'dayOffsetMinutes': 0,
        'commitment': true,
      });
      expect(find.text('Plan sent to the bridge'), findsOneWidget);
    });

    planTest('an emptied field switches that rule off', (tester) async {
      await pump(tester, const TradingPlanScreen());
      await connect(tester, plan: _planFrame(now));
      await tester.enterText(find.byKey(const Key('plan-max-entries')), '');
      await tester.tap(find.byKey(const Key('plan-save')));
      await tester.pump();
      final rules = fake.sent.single.plan['rules']! as Map;
      expect(rules.containsKey('maxEntriesPerDay'), isFalse);
      expect(rules['dailyLossLimitPercent'], 2.0);
    });

    planTest('refuses a value the bridge would reject, and sends nothing', (tester) async {
      await pump(tester, const TradingPlanScreen());
      await connect(tester, plan: _planFrame(now));
      await tester.enterText(find.byKey(const Key('plan-daily-loss')), '75');
      await tester.tap(find.byKey(const Key('plan-save')));
      await tester.pump();
      expect(fake.sent, isEmpty);
      expect(tester.widget<Text>(find.byKey(const Key('plan-error'))).data, contains('Daily loss limit must be above 0 and at most 50'));
    });

    planTest('refuses half a pause rule', (tester) async {
      await pump(tester, const TradingPlanScreen());
      await connect(tester, plan: _planFrame(now));
      await tester.enterText(find.byKey(const Key('plan-cooldown-minutes')), '');
      await tester.tap(find.byKey(const Key('plan-save')));
      await tester.pump();
      expect(fake.sent, isEmpty);
      expect(tester.widget<Text>(find.byKey(const Key('plan-error'))).data, contains('fill in both'));
    });

    planTest('says so when the plan could not be sent', (tester) async {
      fake.accept = false;
      await pump(tester, const TradingPlanScreen());
      await connect(tester, plan: _planFrame(now));
      await tester.tap(find.byKey(const Key('plan-save')));
      await tester.pump();
      expect(tester.widget<Text>(find.byKey(const Key('plan-error'))).data, contains('was not sent'));
      expect(find.text('Plan sent to the bridge'), findsNothing);
    });

    planTest('a preset fills the fields without sending anything', (tester) async {
      await pump(tester, const TradingPlanScreen());
      await connect(tester, plan: _planFrame(now));
      await tester.tap(find.text('Conservative'));
      await tester.pump();
      expect(tester.widget<TextField>(find.byKey(const Key('plan-daily-loss'))).controller!.text, '1');
      expect(tester.widget<TextField>(find.byKey(const Key('plan-risk-per-order'))).controller!.text, '0.5');
      expect(fake.sent, isEmpty);
    });

    planTest('a first plan starts its day at the phone\'s own midnight and holds the trader to it', (tester) async {
      await pump(tester, const TradingPlanScreen());
      await connect(tester);
      await tester.enterText(find.byKey(const Key('plan-daily-loss')), '2');
      await tester.tap(find.byKey(const Key('plan-save')));
      await tester.pump();
      expect(fake.sent.single.plan['dayOffsetMinutes'], DateTime.now().timeZoneOffset.inMinutes);
      expect(fake.sent.single.plan['commitment'], isTrue);
    });

    planTest('switching "Hold me to it" off is sent as asked', (tester) async {
      await pump(tester, const TradingPlanScreen());
      await connect(tester, plan: _planFrame(now));
      await tester.tap(find.byKey(const Key('plan-commitment-switch')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('plan-save')));
      await tester.pump();
      expect(fake.sent.single.plan['commitment'], isFalse);
    });

    planTest('shows a waiting looser change and the lock in force', (tester) async {
      await pump(tester, const TradingPlanScreen());
      await connect(
        tester,
        plan: _planFrame(
          now,
          lock: {'code': 'PLAN_DAILY_LOSS', 'reason': 'Daily loss limit reached: equity fell 2.1%.', 'until': now + 3600000},
          pending: {
            'rules': {'dailyLossLimitPercent': 10},
            'dayOffsetMinutes': 0,
            'commitment': true,
            'effectiveAt': now + 3600000,
          },
        ),
      );
      expect(find.byKey(const Key('plan-pending')), findsOneWidget);
      expect(find.textContaining('Daily loss limit reached · until'), findsOneWidget);
      expect(find.textContaining('equity fell 2.1%'), findsOneWidget);
    });

    planTest('a later state from the bridge does not overwrite what is being typed', (tester) async {
      await pump(tester, const TradingPlanScreen());
      await connect(tester, plan: _planFrame(now));
      await tester.enterText(find.byKey(const Key('plan-daily-loss')), '1');
      fake.emit(_planFrame(now, entries: 3));
      await tester.pump();
      await tester.pump();
      expect(tester.widget<TextField>(find.byKey(const Key('plan-daily-loss'))).controller!.text, '1');
    });

    for (final scale in [1.3, 1.6]) {
      planTest('lays out without overflow at ${scale}x text', (tester) async {
        await pump(tester, const TradingPlanScreen(), textScale: scale);
        await connect(tester, plan: _planFrame(now));
        await tester.tap(find.byKey(const Key('plan-hours-switch')));
        await tester.pump();
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('PlanStatusStrip', () {
    planTest('shows nothing for an account without a plan', (tester) async {
      await pump(tester, const Scaffold(body: PlanStatusStrip()));
      await connect(tester);
      expect(find.byType(Text), findsNothing);
    });

    planTest('shows nothing for a plan with no rules', (tester) async {
      await pump(tester, const Scaffold(body: PlanStatusStrip()));
      await connect(tester, plan: _planFrame(now, rules: {}));
      expect(find.byType(Text), findsNothing);
    });

    planTest('shows the room left today', (tester) async {
      await pump(tester, const Scaffold(body: PlanStatusStrip()));
      await connect(tester, plan: _planFrame(now), equity: 9950);
      expect(find.textContaining('Room today'), findsOneWidget);
      expect(find.textContaining('3 of 5 entries left'), findsOneWidget);
      expect(find.textContaining('Close to a limit'), findsNothing);
    });

    planTest('warns when the room is nearly gone', (tester) async {
      await pump(tester, const Scaffold(body: PlanStatusStrip()));
      await connect(tester, plan: _planFrame(now), equity: 9840);
      expect(find.textContaining('Close to a limit'), findsOneWidget);
    });

    planTest('says why entries are locked and until when, and that closing still works', (tester) async {
      await pump(tester, const Scaffold(body: PlanStatusStrip()));
      await connect(tester, plan: _planFrame(now, lock: {'code': 'PLAN_COOLDOWN', 'reason': 'Pause.', 'until': now + 600000}));
      expect(find.textContaining('Pause after losses · until'), findsOneWidget);
      expect(find.textContaining('Closing and protecting positions still works'), findsOneWidget);
    });

    planTest('ignores a lock whose end time has passed', (tester) async {
      await pump(tester, const Scaffold(body: PlanStatusStrip()));
      await connect(tester, plan: _planFrame(now, lock: {'code': 'PLAN_COOLDOWN', 'reason': 'Pause.', 'until': now - 1000}));
      expect(find.textContaining('Pause after losses'), findsNothing);
      expect(find.textContaining('Room today'), findsOneWidget);
    });
  });

  group('order ticket', () {
    Finder sendButton() => find.descendant(of: find.byType(CommandBarScreen), matching: find.byType(FilledButton)).last;

    planTest('disables Send and says why while the plan is refusing entries', (tester) async {
      await pump(tester, const Scaffold(body: CommandBarScreen()));
      await connect(tester, plan: _planFrame(now, lock: {'code': 'PLAN_DAILY_LOSS', 'reason': 'Limit.', 'until': now + 3600000}));
      fake.emit(demoTickFrame(now, 0));
      await tester.pump();
      await tester.pump();
      expect(find.text('Locked by your plan'), findsOneWidget);
      expect(tester.widget<FilledButton>(sendButton()).onPressed, isNull);
      expect(find.textContaining('Daily loss limit reached · until'), findsOneWidget);
    });

    planTest('shows the room left above Send when the plan allows entries', (tester) async {
      await pump(tester, const Scaffold(body: CommandBarScreen()));
      await connect(tester, plan: _planFrame(now), equity: 9950);
      expect(find.text('Locked by your plan'), findsNothing);
      expect(find.textContaining('Room today'), findsOneWidget);
    });
  });
}
