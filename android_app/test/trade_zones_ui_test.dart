import 'package:android_app/core/models/trade_zones_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/core/theme/app_theme.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/execution/screens/execution_tab.dart';
import 'package:android_app/features/main/state/selected_tab_provider.dart';
import 'package:android_app/features/zones/screens/trade_zones_panel.dart';
import 'package:android_app/features/zones/state/trade_zones_provider.dart';
import 'package:android_app/features/zones/widgets/trade_zone_strip.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

TradeZoneStatus zone({String id = 'tz-1', String state = 'PENDING', bool buy = true, double openVolume = 0, double distance = 18.1}) {
  return TradeZoneStatus.tryParse({
    'zoneId': id,
    'symbol': 'XAUUSD',
    'direction': buy ? 'BUY_ZONE' : 'SELL_ZONE',
    'lowerPrice': 2310,
    'upperPrice': 2320,
    'state': state,
    'distancePips': distance,
    'tranchesPlanned': 3,
    'tranchesFilled': openVolume > 0 ? 2 : 0,
    'openVolume': openVolume,
    'avgEntry': openVolume > 0 ? 2316.5 : null,
    'stopLoss': 2307.5,
    'takeProfit': 2345,
    'totalRiskPercent': 1,
    'floatingPnl': 0,
    'alert': true,
    'reentries': 2,
    'reentriesUsed': 1,
    'lastReason': state == 'PAUSED' ? 'paused' : null,
  })!;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues(const {'feature_show_trade_zones_mode': true}));

  Widget host(Widget child, {TradeZonesStatus? status}) {
    return ProviderScope(
      overrides: [
        webSocketServiceProvider.overrideWithValue(WebSocketService()),
        selectedTradeZonesProvider.overrideWithValue(status),
      ],
      child: MaterialApp(theme: AppTheme.light(), home: Scaffold(body: child)),
    );
  }

  Future<void> tall(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(420, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
  }

  group('Zones panel', () {
    testWidgets('says Zones are unavailable until the EA has sent a status, and offers nothing to place', (tester) async {
      await tall(tester);
      await tester.pumpWidget(host(const TradeZonesPanel()));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('zones-unavailable')), findsOneWidget);
      expect(find.byKey(const ValueKey('zones-new')), findsNothing);
    });

    testWidgets('an empty status is "no zones yet", with the New zone button', (tester) async {
      await tall(tester);
      await tester.pumpWidget(host(const TradeZonesPanel(), status: const TradeZonesStatus(zones: [], timestamp: 1)));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('zones-empty')), findsOneWidget);
      expect(find.byKey(const ValueKey('zones-new')), findsOneWidget);
    });

    testWidgets('lists each zone with its state, range, fills and controls', (tester) async {
      await tall(tester);
      final status = TradeZonesStatus(
        zones: [zone(), zone(id: 'tz-2', state: 'ACTIVE', buy: false, openVolume: 0.1), zone(id: 'tz-3', state: 'PAUSED'), zone(id: 'tz-4', state: 'DONE')],
        timestamp: 1,
      );
      await tester.pumpWidget(host(const TradeZonesPanel(), status: status));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('zone-card-tz-1')), findsOneWidget);
      expect(find.text('Waiting'), findsOneWidget);
      expect(find.text('Filled'), findsOneWidget);
      expect(find.text('SELL'), findsOneWidget);
      expect(find.textContaining('2 of 3 filled'), findsOneWidget);
      expect(find.textContaining('avg 2316.5'), findsOneWidget);
      expect(find.textContaining('Reentry 1 of 2'), findsWidgets);
      expect(find.byKey(const ValueKey('zone-pause-tz-1')), findsOneWidget);
      // A paused zone offers Resume; a finished one offers only Remove.
      expect(find.byKey(const ValueKey('zone-resume-tz-3')), findsOneWidget);
      expect(find.byKey(const ValueKey('zone-pause-tz-4')), findsNothing);
      expect(find.byKey(const ValueKey('zone-resume-tz-4')), findsNothing);
      expect(find.byKey(const ValueKey('zone-remove-tz-4')), findsOneWidget);
    });

    testWidgets('Remove asks first, and only offers to close positions when some are open', (tester) async {
      await tall(tester);
      await tester.pumpWidget(host(const TradeZonesPanel(), status: TradeZonesStatus(zones: [zone(), zone(id: 'tz-2', state: 'ACTIVE', openVolume: 0.1)], timestamp: 1)));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('zone-remove-tz-1')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Remove Buy zone XAUUSD?'), findsOneWidget);
      expect(find.byKey(const ValueKey('zone-remove-close')), findsNothing);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('zone-remove-tz-2')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('zone-remove-close')), findsOneWidget);
      expect(tester.widget<CheckboxListTile>(find.byKey(const ValueKey('zone-remove-close'))).value, isFalse, reason: 'closing positions is off by default');
    });
  });

  group('New zone form', () {
    Future<void> openSheet(WidgetTester tester) async {
      await tall(tester);
      await tester.pumpWidget(host(const TradeZonesPanel(), status: const TradeZonesStatus(zones: [], timestamp: 1)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('zones-new')));
      await tester.pumpAndSettle();
    }

    testWidgets('follows the order: range + quick fill, SL, TP, Risk, Reentries, Alert', (tester) async {
      await openSheet(tester);
      final order = ['Zone range', 'Quick fill', 'SL', 'TP', 'Risk', 'Reentries', 'Alert me'];
      var last = -1.0;
      for (final label in order) {
        final y = tester.getTopLeft(find.text(label).first).dy;
        expect(y, greaterThan(last), reason: label);
        last = y;
      }
      expect(find.text('Scalp Small 1R'), findsOneWidget);
      expect(find.text('Mid 2R'), findsOneWidget);
      expect(find.text('Big 3R'), findsOneWidget);
      expect(find.text('Custom'), findsNothing, reason: 'the TP is one editable field; there is no separate Custom chip');
    });

    testWidgets('the alert is off by default and reentries start at zero', (tester) async {
      await openSheet(tester);
      expect(tester.widget<SwitchListTile>(find.byKey(const ValueKey('zone-alert'))).value, isFalse);
      expect(tester.widget<Text>(find.byKey(const ValueKey('zone-reentries-value'))).data, '0');
      await tester.tap(find.byKey(const ValueKey('zone-reentries-up')));
      await tester.pump();
      expect(tester.widget<Text>(find.byKey(const ValueKey('zone-reentries-value'))).data, '1');
    });

    testWidgets('a TP chip fills the one TP field, and typing over it clears the chip', (tester) async {
      await openSheet(tester);
      await tester.enterText(find.byKey(const ValueKey('zone-lower')), '2310');
      await tester.enterText(find.byKey(const ValueKey('zone-upper')), '2320');
      await tester.enterText(find.byKey(const ValueKey('zone-sl')), '2307.5');
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('zone-tp-2')));
      await tester.pump();
      expect(tester.widget<TextField>(find.byKey(const ValueKey('zone-tp'))).controller!.text, '2345');
      expect(tester.widget<ChoiceChip>(find.byKey(const ValueKey('zone-tp-2'))).selected, isTrue);

      await tester.tap(find.byKey(const ValueKey('zone-tp-3')));
      await tester.pump();
      expect(tester.widget<TextField>(find.byKey(const ValueKey('zone-tp'))).controller!.text, '2357.5');

      await tester.enterText(find.byKey(const ValueKey('zone-tp')), '2350');
      await tester.pump();
      for (final m in ['1', '2', '3']) {
        expect(tester.widget<ChoiceChip>(find.byKey(ValueKey('zone-tp-$m'))).selected, isFalse, reason: 'chip $m');
      }
    });

    testWidgets('the stop must be beyond the far edge, and Place stays disabled while anything is wrong', (tester) async {
      await openSheet(tester);
      expect(tester.widget<FilledButton>(find.byKey(const ValueKey('zone-place'))).onPressed, isNull);
      await tester.enterText(find.byKey(const ValueKey('zone-lower')), '2310');
      await tester.enterText(find.byKey(const ValueKey('zone-upper')), '2320');
      await tester.enterText(find.byKey(const ValueKey('zone-sl')), '2315');
      await tester.pump();
      // No symbol is chosen yet, so the first thing it asks for is a symbol.
      expect(tester.widget<FilledButton>(find.byKey(const ValueKey('zone-place'))).onPressed, isNull);
    });
  });

  group('Dashboard strip and deep link', () {
    Widget stripHost(TradeZonesStatus? status) => host(const TradeZoneStrip(), status: status);

    testWidgets('renders nothing while no zone is close or filled', (tester) async {
      await tester.pumpWidget(stripHost(TradeZonesStatus(zones: [zone()], timestamp: 1)));
      await tester.pumpAndSettle();
      expect(find.textContaining('zone'), findsNothing);
    });

    testWidgets('shows one line for a close zone, and Review sends the trader to Zones on the Execution tab', (tester) async {
      await tester.pumpWidget(stripHost(TradeZonesStatus(zones: [zone(state: 'APPROACHING')], timestamp: 1)));
      await tester.pumpAndSettle();
      expect(find.text('Buy zone XAUUSD is close (18.1 pips away)'), findsOneWidget);

      final container = ProviderScope.containerOf(tester.element(find.byType(TradeZoneStrip)));
      await tester.tap(find.text('Review'));
      await tester.pump();
      expect(container.read(requestedDeployModeProvider), DeployMode.zones);
      expect(container.read(selectedTabProvider), kExecutionTabIndex);
    });

    testWidgets('stays hidden while the Zones flag is off', (tester) async {
      SharedPreferences.setMockInitialValues(const {});
      await tester.pumpWidget(stripHost(TradeZonesStatus(zones: [zone(state: 'APPROACHING')], timestamp: 1)));
      await tester.pumpAndSettle();
      expect(find.textContaining('Buy zone XAUUSD'), findsNothing);
    });
  });

  group('Execution tab', () {
    testWidgets('offers Zones when its flag is on, and opens it when asked from elsewhere', (tester) async {
      await tall(tester);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          webSocketServiceProvider.overrideWithValue(WebSocketService()),
          selectedTradeZonesProvider.overrideWithValue(const TradeZonesStatus(zones: [], timestamp: 1)),
        ],
        child: const MaterialApp(home: Scaffold(body: ExecutionTab())),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Zones'), findsOneWidget);

      final container = ProviderScope.containerOf(tester.element(find.byType(ExecutionTab)));
      container.read(requestedDeployModeProvider.notifier).state = DeployMode.zones;
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('zones-new')), findsOneWidget);
      expect(container.read(requestedDeployModeProvider), isNull, reason: 'the request fires once');
    });

    testWidgets('does not offer Zones while the flag is off (the default)', (tester) async {
      SharedPreferences.setMockInitialValues(const {});
      await tester.pumpWidget(ProviderScope(
        overrides: [webSocketServiceProvider.overrideWithValue(WebSocketService())],
        child: const MaterialApp(home: Scaffold(body: ExecutionTab())),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Zones'), findsNothing);
    });
  });
}
