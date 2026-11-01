import 'dart:async';

import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/core/settings/selected_symbol_provider.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/dashboard/widgets/max_lot_ladder_form.dart';
import 'package:android_app/features/dashboard/widgets/strategy_n_night_scalp_form.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The pair picked in one form must carry over to the next form opened,
/// instead of every form re-seeding from the EA's attached chart symbol.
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

  Future<ProviderContainer> pump(WidgetTester tester, Widget form, {String? picked}) async {
    await tester.binding.setSurfaceSize(const Size(800, 2000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final container = ProviderContainer(overrides: [webSocketServiceProvider.overrideWithValue(fake)]);
    addTearDown(container.dispose);
    if (picked != null) container.read(selectedSymbolProvider.notifier).state = picked;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(home: Scaffold(body: form)),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  /// The forms read dashboard state, which builds DashboardNotifier, whose
  /// 1-second staleness watchdog outlives the widget tree -- and flutter_test
  /// checks for pending timers before tearDown runs. So each test ends here.
  Future<void> finish(WidgetTester tester, ProviderContainer container) async {
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
  }

  testWidgets('a form opens on the previously picked symbol', (tester) async {
    final container = await pump(tester, const StrategyNNightScalpForm(), picked: 'GBPUSD');
    expect(find.text('GBPUSD'), findsOneWidget);
    await finish(tester, container);
  });

  testWidgets('max lot form prefers the picked symbol over the chart symbol', (tester) async {
    final container = await pump(tester, const MaxLotLadderForm(), picked: 'GBPUSD');
    expect(find.text('GBPUSD'), findsOneWidget);
    await finish(tester, container);
  });

  testWidgets('with nothing picked a standing form starts empty', (tester) async {
    final container = await pump(tester, const StrategyNNightScalpForm());
    expect(container.read(selectedSymbolProvider), isNull);
    expect(find.text('GBPUSD'), findsNothing);
    await finish(tester, container);
  });

  testWidgets('picking a symbol in a form is remembered for the next form', (tester) async {
    final container = await pump(tester, const StrategyNNightScalpForm());

    await tester.tap(find.byKey(const ValueKey('symbol-selector-field')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('symbol-picker-search')), 'GBPUSD');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('symbol-manual-entry')));
    await tester.pumpAndSettle();

    expect(container.read(selectedSymbolProvider), 'GBPUSD');
    await finish(tester, container);
  });
}
