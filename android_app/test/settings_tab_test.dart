import 'dart:async';

import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/core/settings/feature_flag_catalog.dart';
import 'package:android_app/core/settings/feature_flags_providers.dart';
import 'package:android_app/core/settings/app_lock_providers.dart';
import 'package:android_app/core/settings/app_lock_repository.dart';
import 'package:android_app/core/settings/secure_key_value_store.dart';
import 'package:android_app/features/main/state/selected_tab_provider.dart';
import 'package:android_app/features/onboarding/screens/setup_screen.dart';
import 'package:android_app/core/theme/app_design.dart';
import 'package:android_app/core/theme/design_providers.dart';
import 'package:android_app/features/settings/screens/settings_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The Settings tab reaches dashboard state for the EA Tuning section, so a
/// bare container would try to build the real WebSocketService (and trip over
/// the unresolved settingsProvider). This stands in with silent streams.
class _SilentWebSocketService extends WebSocketService {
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

/// App Lock (Connection & security card) reads secure storage, which has no
/// platform channel under test: its load would hang until its own 5-second
/// fail-open timeout, a timer still pending when the test ends.
class _MemorySecureStore implements SecureKeyValueStore {
  final Map<String, String> _data = {};

  @override
  Future<String?> read(String key) async => _data[key];

  @override
  Future<void> write(String key, String value) async => _data[key] = value;

  @override
  Future<void> delete(String key) async => _data.remove(key);
}

void main() {
  late ProviderContainer container;
  late _SilentWebSocketService fakeService;
  var containerDisposed = false;

  /// The Settings header (the new design is on by default) and the EA
  /// Tuning section both read dashboard state, which builds DashboardNotifier,
  /// whose 1-second periodic staleness watchdog outlives the widget tree. So
  /// every test that pumps the tab must dispose the container inside its own
  /// body -- flutter_test asserts no timers are pending before tearDown runs.
  void disposeContainer() {
    if (containerDisposed) return;
    containerDisposed = true;
    container.dispose();
  }

  setUp(() {
    // FeatureFlagsNotifier loads from SharedPreferences in its constructor,
    // so this must be seeded before the first pump or it throws
    // MissingPluginException.
    SharedPreferences.setMockInitialValues(const {});
    fakeService = _SilentWebSocketService();
    containerDisposed = false;
    container = ProviderContainer(
      overrides: [
        webSocketServiceProvider.overrideWithValue(fakeService),
        appLockRepositoryProvider.overrideWithValue(AppLockRepository(store: _MemorySecureStore())),
      ],
    );
  });

  tearDown(() async {
    disposeContainer();
    await fakeService.disposeFake();
  });

  /// Bounded pump, for anything that force-expands the EA Tuning section.
  ///
  /// That section watches dashboardProvider, whose DashboardNotifier runs a
  /// 1-second periodic staleness watchdog. pumpAndSettle waits for the timer
  /// queue to drain, which a periodic timer never does, so it times out --
  /// pumping a fixed span past the expansion animation instead.
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> pump(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));


    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: SettingsTab())),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('layout', () {
    testWidgets('shows the search field and every section header', (tester) async {
      await pump(tester);

      expect(find.text('Search settings'), findsOneWidget);
      for (final section in SettingsSection.values) {
        expect(find.text(section.label), findsOneWidget, reason: '${section.label} section missing');
      }
      expect(find.text('Also configured elsewhere'), findsOneWidget);
      disposeContainer();
    });

    testWidgets('Execution starts expanded, the rest collapsed', (tester) async {
      // One open section teaches that these are accordions; a fully collapsed
      // screen reads as a broken menu. Execution is the most-touched.
      await pump(tester);

      expect(find.text('Price ↔ Points Calculator'), findsOneWidget);
      // Activity's only flag lives inside a collapsed card.
      expect(find.text('Structure Map'), findsNothing);
      disposeContainer();
    });

    testWidgets('tapping a collapsed section reveals its settings', (tester) async {
      await pump(tester);

      await tester.tap(find.text('Activity'));
      await tester.pumpAndSettle();

      expect(find.text('Structure Map'), findsOneWidget);
      disposeContainer();
    });
  });

  group('search', () {
    testWidgets('reveals matches inside collapsed sections without tapping', (tester) async {
      // The whole point of search: a match hidden inside a collapsed card is
      // the opposite of finding it.
      await pump(tester);
      expect(find.text('Rescue Hedge'), findsNothing);

      await tester.enterText(find.byType(TextField), 'rescue');
      await settle(tester);

      expect(find.text('Rescue Hedge'), findsOneWidget);
      disposeContainer();
    });

    testWidgets('finds the Trail Past Breakeven card by its settings, not only its name', (tester) async {
      // "distance" and "step" appear nowhere in the other EA Tuning cards'
      // labels, so the section's keyword list has to carry them.
      await pump(tester);
      expect(find.text('Trail Past Breakeven'), findsNothing);

      await tester.enterText(find.byType(TextField), 'distance');
      await settle(tester);

      expect(find.text('Trail Past Breakeven'), findsOneWidget);
      disposeContainer();
    });

    testWidgets('hides sections with no match', (tester) async {
      await pump(tester);

      await tester.enterText(find.byType(TextField), 'rescue');
      await settle(tester);

      // Rescue Hedge's switch lives in the Risk & automation card, beside its numbers.
      expect(find.text('Risk & automation (EA)'), findsOneWidget);
      expect(find.text('Activity'), findsNothing);
      expect(find.text('Price ↔ Points Calculator'), findsNothing);
      disposeContainer();
    });

    testWidgets('matches on subtitle text too, not just the title', (tester) async {
      await pump(tester);

      // 'VWAP' appears in the VWAP Fade Mode subtitle and title; 'breakdown'
      // only in Detailed Tranche Preview's subtitle.
      await tester.enterText(find.byType(TextField), 'breakdown');
      await tester.pumpAndSettle();

      expect(find.text('Detailed Tranche Preview'), findsOneWidget);
      disposeContainer();
    });

    testWidgets('searches the cross-links as well as the flags', (tester) async {
      await pump(tester);

      await tester.enterText(find.byType(TextField), 'HMAC');
      await tester.pumpAndSettle();

      expect(find.text('Bridge connection'), findsOneWidget);
      disposeContainer();
    });

    testWidgets('shows an empty state when nothing matches', (tester) async {
      await pump(tester);

      await tester.enterText(find.byType(TextField), 'zzzznotasetting');
      await tester.pumpAndSettle();

      expect(find.textContaining('No settings match'), findsOneWidget);
      disposeContainer();
    });

    testWidgets('clearing the search restores the collapsed layout', (tester) async {
      await pump(tester);

      await tester.enterText(find.byType(TextField), 'rescue');
      await settle(tester);
      await tester.tap(find.byIcon(Icons.clear));
      await settle(tester);

      expect(find.text('Activity'), findsOneWidget);
      expect(find.text('Structure Map'), findsNothing);
      disposeContainer();
    });
  });

  group('appearance', () {
    testWidgets('lists every design and switches to the one tapped', (tester) async {
      await pump(tester);
      await tester.enterText(find.byType(TextField), 'design');
      await tester.pumpAndSettle();

      for (final design in AppDesign.values) {
        expect(find.byKey(ValueKey('design-${design.id}')), findsOneWidget, reason: design.label);
      }
      await tester.tap(find.byKey(const ValueKey('design-carbon')));
      await tester.pumpAndSettle();

      expect(container.read(designProvider), AppDesign.carbon);
      disposeContainer();
    });
  });

  group('toggling', () {
    testWidgets('tapping the row, not just the switch, toggles the flag', (tester) async {
      // The previous hand-rolled tile put a bare CupertinoSwitch in a Row, so
      // the switch itself was the only hit target.
      await pump(tester);
      final before = container.read(featureFlagsProvider).showPricePointsCalc;

      await tester.tap(find.text('Price ↔ Points Calculator'));
      await tester.pumpAndSettle();

      expect(container.read(featureFlagsProvider).showPricePointsCalc, !before);
      disposeContainer();
    });
  });

  group('cross-links', () {
    testWidgets('a tile that lives on another tab switches to it', (tester) async {
      await pump(tester);
      expect(container.read(selectedTabProvider), kDashboardTabIndex);

      await tester.tap(find.text('Also configured elsewhere'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Standing rules'));
      await tester.pumpAndSettle();

      expect(container.read(selectedTabProvider), kPositionsTabIndex);
      disposeContainer();
    });

    testWidgets('the bridge tile pushes the setup screen instead', (tester) async {
      // Connection settings are their own screen, not another tab.
      await pump(tester);

      await tester.tap(find.text('Connection & security'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Bridge connection'));
      await tester.pumpAndSettle();

      expect(find.byType(SetupScreen), findsOneWidget);
      expect(container.read(selectedTabProvider), kDashboardTabIndex);
      disposeContainer();
    });
  });

  group('reset to defaults', () {
    testWidgets('confirms first, and sends nothing on cancel', (tester) async {
      await pump(tester);
      container.read(featureFlagsProvider.notifier).setShowStructureMap(false);

      await tester.dragUntilVisible(
        find.text('Reset all to defaults'),
        find.byType(ListView),
        const Offset(0, -100),
      );
      await tester.tap(find.text('Reset all to defaults'));
      await tester.pumpAndSettle();

      expect(find.text('Reset all settings?'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();

      expect(container.read(featureFlagsProvider).showStructureMap, isFalse);
      disposeContainer();
    });

    testWidgets('restores the shipped defaults, including the three that ship OFF', (tester) async {
      await pump(tester);
      final notifier = container.read(featureFlagsProvider.notifier);
      notifier.setShowStructureMap(false);
      notifier.setShowRescueHedge(true);
      notifier.setShowProfitCycle(true);
      await tester.pumpAndSettle();

      await tester.dragUntilVisible(
        find.text('Reset all to defaults'),
        find.byType(ListView),
        const Offset(0, -100),
      );
      await tester.tap(find.text('Reset all to defaults'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Reset'));
      await tester.pumpAndSettle();

      final flags = container.read(featureFlagsProvider);
      expect(flags.showStructureMap, isTrue, reason: 'a default-on flag comes back on');
      expect(flags.showRescueHedge, isFalse, reason: 'reset means shipped state, not everything-on');
      // The one that opens positions on its own must come back off too --
      // a reset that left it armed would be the worst possible default.
      expect(flags.showProfitCycle, isFalse);
      disposeContainer();
    });
  });

  group('catalog integrity', () {
    test('every descriptor has a unique id', () {
      final ids = kFeatureFlagCatalog.map((f) => f.id).toList();
      expect(ids.toSet().length, ids.length);
    });

    test('covers all eighteen flags', () {
      // A proxy for "added a flag but forgot the catalogue entry" -- Dart has
      // no compile-time reflection over FeatureFlags' fields, so this pins
      // the count instead. Bumped from 12 to 13 when showNews (News feed,
      // docs/NEWS_FEED_PLAN.md) was added, and from 13 to 14 for
      // showMarketSessions -- which the Market Sessions card shipped without,
      // making it a Dynamic Visibility Engine regression of exactly the kind
      // docs/DESIGN_SYSTEM.md's rule 3 names. Both bumps are the failure this
      // test exists to force. Down to 13 when the Trade Copier broadcast
      // switch was replaced by per-account copy trading (Settings > Copy
      // trading), which is not a visibility flag. Back up to 14 for showAssistant,
      // and to 16 for showNightScalpMode/showSwingMode (standing strategies),
      // and to 17 for showMaxLotMode (Execution tab Max Lot ladder), and to 18 for
      // useExperimentalDesign (test-only Dashboard layout).
      expect(kFeatureFlagCatalog, hasLength(18));
    });

    test('every descriptor is bound to a distinct flag', () {
      // Guards a copy-paste catalogue entry that reads one flag but writes
      // another -- the tile would look right and toggle the wrong setting.
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(featureFlagsProvider.notifier);

      for (final descriptor in kFeatureFlagCatalog) {
        final before = descriptor.read(container.read(featureFlagsProvider));
        descriptor.write(notifier, !before);
        expect(
          descriptor.read(container.read(featureFlagsProvider)),
          !before,
          reason: '${descriptor.id} does not read back what it writes',
        );
        descriptor.write(notifier, before);
      }
    });
  });
}
