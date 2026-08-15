import 'package:android_app/core/models/mtf_structure.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/activity/providers/chart_trading_provider.dart';
import 'package:android_app/features/activity/screens/structure_map_screen.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'mtf_structure_test.dart' show broadcast;

/// The Re-run control's behaviour around arriving broadcasts.
///
/// The EA answers a re-run with a *broadcast*, not a reply, so there is no
/// future to await and no error frame to catch. What is covered here: the
/// idle and send-failure states, that picking a preset costs the EA nothing,
/// that an unrelated periodic broadcast leaves the control alone, and that
/// the sections re-label from whatever preset actually comes back.
///
/// Not covered, and deliberately so: the in-flight spinner, the
/// requestId-match that settles it, and the 15s timeout. Reaching those
/// needs a send that succeeds, which means a connected socket -- there is no
/// fake for [WebSocketService] in this suite, and building one just for this
/// would test the fake rather than the screen. Those three paths are
/// verified end-to-end against a live EA instead (see the plan's
/// verification step for the re-run path).
void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(const {});
  });

  setUpAll(() {
    final view = TestWidgetsFlutterBinding.ensureInitialized().platformDispatcher.views.first;
    view.physicalSize = const Size(1200, 4000);
    view.devicePixelRatio = 1.0;
  });

  tearDownAll(() {
    final view = TestWidgetsFlutterBinding.ensureInitialized().platformDispatcher.views.first;
    view.resetPhysicalSize();
    view.resetDevicePixelRatio();
  });

  /// Stands in for the notifier's per-account state so a "broadcast" can be
  /// delivered mid-test: the screen reads [mtfStructureProvider], which is
  /// overridden here to follow this writable source. No live socket, so
  /// nothing the screen sends actually leaves.
  final source = StateProvider<MtfStructureMap?>((ref) => MtfStructureMap.fromJson(broadcast()));

  late ProviderContainer container;

  Widget screen() {
    return ProviderScope(
      overrides: [
        webSocketServiceProvider.overrideWithValue(WebSocketService()),
        mtfStructureProvider.overrideWith((ref) => ref.watch(source)),
        structureSnapshotProvider.overrideWithValue(null),
      ],
      child: Consumer(
        builder: (context, ref, _) {
          container = ProviderScope.containerOf(context);
          return const MaterialApp(home: StructureMapScreen());
        },
      ),
    );
  }

  void emitBroadcast(MtfStructureMap map) => container.read(source.notifier).state = map;

  testWidgets('starts idle, with the button offering a re-run', (tester) async {
    await tester.pumpWidget(screen());
    await tester.pumpAndSettle();

    expect(find.text('Re-run analysis'), findsOneWidget);
    expect(find.text('Analysing…'), findsNothing);
  });

  testWidgets('reports honestly when the request could not be sent', (tester) async {
    // No live socket, so the send fails -- which must surface as a stated
    // reason, not a spinner that never resolves.
    await tester.pumpWidget(screen());
    await tester.pumpAndSettle();

    await tester.tap(find.text('Re-run analysis'));
    await tester.pumpAndSettle();

    expect(find.textContaining('not connected to the bridge'), findsOneWidget);
    expect(find.text('Analysing…'), findsNothing);
  });

  testWidgets('lets the trader pick a preset without firing a request', (tester) async {
    // Selecting is free; only Re-run costs the EA anything. A mis-tap on the
    // selector must therefore not reach MT5.
    await tester.pumpWidget(screen());
    await tester.pumpAndSettle();

    await tester.tap(find.text('Scalp · M15/M5/M1'));
    await tester.pumpAndSettle();

    expect(find.text('Analysing…'), findsNothing);
    expect(find.textContaining('not connected'), findsNothing);
  });

  testWidgets('lets the trader pick a symbol without firing a re-run', (tester) async {
    // Selecting is free; only Re-run costs the EA anything -- same contract
    // as the preset chips above, now extended to the symbol picker.
    await tester.pumpWidget(screen());
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('symbol-selector-field')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('symbol-picker-search')), 'EURUSD');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('symbol-manual-entry')));
    await tester.pumpAndSettle();

    expect(find.text('Analysing…'), findsNothing);
    expect(find.textContaining('not connected'), findsNothing);
  });

  testWidgets('a periodic broadcast for a different symbol is not shown as the selected pair', (tester) async {
    await tester.pumpWidget(screen());
    await tester.pumpAndSettle();
    expect(find.text('D1 — Macro Baseline'), findsOneWidget);

    // The EA's own chart symbol keeps broadcasting periodically regardless
    // of what the trader has selected in the app.
    emitBroadcast(MtfStructureMap.fromJson(broadcast(overrides: {
      'symbol': 'EURUSD',
      'macroBias': 'EXPANSION',
      'onDemand': false,
      'requestId': '',
    })));
    await tester.pumpAndSettle();

    expect(find.text('D1 — Macro Baseline'), findsNothing);
    expect(find.text('Expansion'), findsNothing);
    expect(find.textContaining('No cached reading for XAUUSD'), findsOneWidget);
  });

  testWidgets('an unrelated periodic broadcast does not disturb the idle button', (tester) async {
    await tester.pumpWidget(screen());
    await tester.pumpAndSettle();

    emitBroadcast(MtfStructureMap.fromJson(broadcast(overrides: {
      'macroBias': 'EXPANSION',
      'onDemand': false,
      'requestId': '',
    })));
    await tester.pumpAndSettle();

    expect(find.text('Re-run analysis'), findsOneWidget);
    expect(find.text('Expansion'), findsOneWidget);
  });

  testWidgets('re-labels its sections when a different preset arrives', (tester) async {
    await tester.pumpWidget(screen());
    await tester.pumpAndSettle();
    expect(find.text('D1 — Macro Baseline'), findsOneWidget);

    // What a SCALP re-run's answer looks like coming back off the wire.
    emitBroadcast(MtfStructureMap.fromJson(broadcast(overrides: {
      'preset': 'SCALP',
      'macroTf': 'M15',
      'swingTf': 'M5',
      'entryTf': 'M1',
      'onDemand': true,
      'requestId': 'sr-1',
    })));
    await tester.pumpAndSettle();

    expect(find.text('M15 — Macro Baseline'), findsOneWidget);
    expect(find.text('M1 — Intraday Session Setup'), findsOneWidget);
    expect(find.text('D1 — Macro Baseline'), findsNothing);
  });
}
