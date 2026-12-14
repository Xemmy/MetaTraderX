import 'dart:async';
import 'dart:convert';

import 'package:android_app/core/layout/block_layout.dart';
import 'package:android_app/core/models/bridge_inbound_message.dart';
import 'package:android_app/core/models/message_type.dart';
import 'package:android_app/core/models/set_global_breakeven_trail.dart';
import 'package:android_app/core/network/connection_status.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/core/theme/app_tokens.dart';
import 'package:android_app/features/dashboard/dashboard_blocks.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:android_app/features/dashboard/screens/dashboard_tab.dart';
import 'package:android_app/widgets/charts/ring_progress_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Dashboard tab, with accounts actually present -- `widget_test.dart` only
/// ever sees its disconnected empty state.
///
/// The load-bearing case here is the drawdown ring. `strategyRecommendation`
/// is populated solely from a REGIME_SNAPSHOT reply, so before
/// `DashboardNotifier.refreshRiskReading` existed the Dashboard never asked
/// for one and the ring collapsed an unknown drawdown to 0.0 -- rendered in
/// the positive token. That told a trader their risk budget was untouched
/// when the app had simply never been told. See the 'unknown drawdown'
/// group.
class _FakeWebSocketService extends WebSocketService {
  final _status = StreamController<WebSocketConnectionStatus>.broadcast();
  final _msgs = StreamController<BridgeInboundMessage>.broadcast();
  final _err = StreamController<String?>.broadcast();
  final _latency = StreamController<int>.broadcast();

  /// Every GET_REGIME_SNAPSHOT this screen caused, so a test can assert the
  /// Dashboard asks for its own risk read rather than waiting on Execution.
  final regimeRequests = <Map<String, Object?>>[];

  @override
  Stream<WebSocketConnectionStatus> get statusStream => _status.stream;
  @override
  Stream<BridgeInboundMessage> get messages => _msgs.stream;
  @override
  Stream<String?> get errorStream => _err.stream;
  @override
  Stream<int> get latencyStream => _latency.stream;

  /// Every Automation command this screen sent, in order, by wire type --
  /// the Automation switches were previously only asserted to *render*, so
  /// nothing pinned that flipping one actually puts a command on the wire.
  final automationCommands = <String>[];
  final trailPayloads = <Map<String, Object?>>[];

  @override
  bool sendGetRegimeSnapshot(Map<String, Object?> payloadJson, {String? accountId}) {
    regimeRequests.add(payloadJson);
    return true;
  }

  @override
  bool sendEnableAutoStrategy({String? accountId}) {
    automationCommands.add('ENABLE_AUTO_STRATEGY');
    return true;
  }

  @override
  bool sendDisableAutoStrategy({String? accountId}) {
    automationCommands.add('DISABLE_AUTO_STRATEGY');
    return true;
  }

  @override
  bool sendSetGlobalBreakeven(Map<String, Object?> payloadJson, {String? accountId}) {
    automationCommands.add('SET_GLOBAL_BREAKEVEN');
    return true;
  }

  @override
  bool sendSetGlobalBreakevenTrail(Map<String, Object?> payloadJson, {String? accountId}) {
    automationCommands.add('SET_GLOBAL_BREAKEVEN_TRAIL');
    trailPayloads.add(payloadJson);
    return true;
  }

  /// Every SET_EA_CONFIG and SCALE_OUT this screen sent.
  final eaConfigPayloads = <Map<String, Object?>>[];
  final scaleOutPayloads = <Map<String, Object?>>[];

  @override
  bool sendSetEaConfig(Map<String, Object?> payloadJson, {String? accountId}) {
    eaConfigPayloads.add(payloadJson);
    return true;
  }

  @override
  bool sendScaleOut(Map<String, Object?> payloadJson, {String? accountId}) {
    scaleOutPayloads.add(payloadJson);
    return true;
  }

  void emitConnected() => _status.add(WebSocketConnectionStatus.connected);

  void emitAccountInfo({
    required String accountId,
    double balance = 10000.0,
    double equity = 9800.0,
  }) {
    _msgs.add(
      BridgeBroadcastMessage(
        type: MessageType.accountInfo,
        payload: {
          'broker': 'Test Broker',
          'accountId': accountId,
          'balance': balance,
          'equity': equity,
          'currency': 'USD',
          'leverage': 500,
          'server': 'Test-Demo',
        },
        accountId: accountId,
        timestamp: 1735689600000,
      ),
    );
  }

  void emitBasket({
    String accountId = 'acct-1',
    List<Object> positions = const [],
    bool unmanagedTruncated = false,
    Map<String, Object?> extra = const {},
  }) {
    _msgs.add(
      BridgeBroadcastMessage(
        type: MessageType.basketStatus,
        payload: {
          'totalFloatingPnl': -12.5,
          'accountFloatingPnl': -20.0,
          'breakevenEnabled': false,
          'breakevenLocked': false,
          'timestamp': 1735689600000,
          'positions': positions,
          'unmanagedTruncated': unmanagedTruncated,
          'pendingOrders': const [],
          ...extra,
        },
        accountId: accountId,
        timestamp: 1735689600000,
      ),
    );
  }

  /// Bridge-derived SYMBOL_EXPOSURE, pushed straight after each BASKET_STATUS
  /// relay. This -- not BASKET_STATUS -- is what fills `exposureBySymbol`,
  /// which is where `refreshRiskReading` picks the symbol to ask about.
  void emitExposure({String accountId = 'acct-1', required List<Map<String, Object?>> entries}) {
    _msgs.add(
      BridgeBroadcastMessage(
        type: MessageType.symbolExposure,
        payload: {'entries': entries, 'timestamp': 1735689600000},
        accountId: accountId,
        timestamp: 1735689600000,
      ),
    );
  }

  /// The bridge's answer to a GET_REGIME_SNAPSHOT -- the only thing that ever
  /// populates the drawdown reading.
  void emitRegimeSnapshot({String accountId = 'acct-1', double used = 2.5, double max = 10}) {
    _msgs.add(
      BridgeBroadcastMessage(
        type: MessageType.regimeSnapshot,
        payload: {
          'symbol': 'EURUSD',
          'regime': 'RANGING',
          'recommended': 'STRATEGY_X_GRID',
          'adx_value': 14.2,
          'message': 'Market is consolidating.',
          'eaRegime': 'RANGING',
          'atr': 0.00092,
          'smaSlopePips': 1.4,
          'asOfMs': 1700000000000,
          'ageMs': 30000,
          'stale': false,
          'risk': {
            'maxAccountDrawdownPercent': max,
            'usedDrawdownPercent': used,
            'remainingDrawdownPercent': max - used,
            'suggestedMaxRiskPercent': max - used,
          },
        },
        accountId: accountId,
        timestamp: 1735689600000,
      ),
    );
  }

  /// The EA's own confirmation of `g_AutoStrategyActive` (BridgeEA.mq5's
  /// SendAutoStrategyStatus), which is what makes the Auto-Strategy switch
  /// something other than permanently optimistic.
  void emitAutoStrategyStatus({String accountId = 'acct-1', required bool active}) {
    _msgs.add(
      BridgeBroadcastMessage(
        type: MessageType.autoStrategyStatus,
        payload: {'active': active, 'timestamp': 1735689600000},
        accountId: accountId,
        timestamp: 1735689600000,
      ),
    );
  }

  /// An EA_CONFIG frame, optionally carrying the `globalBreakevenTrail` group
  /// (EA 3.90+). `rescue` is required or the app drops the whole frame.
  void emitEaConfig({Map<String, Object?>? trail, Map<String, Object?>? manualTpGuard, String accountId = 'acct-1'}) {
    const rescue = {
      'maxConcurrent': 3,
      'defaultHedgeRatio': 1.0,
      'defaultHedgeSlDistance': 15.0,
      'defaultHarvest': 25.0,
      'rehedgeUsd': 7.5,
      'maxCyclesCeiling': 10,
      'maxHedgesCeiling': 12,
      'maxLossMoney': 50.0,
    };
    _msgs.add(
      BridgeBroadcastMessage(
        type: MessageType.eaConfig,
        payload: {
          'rescue': {'effective': rescue, 'seed': rescue, 'settable': <String>[], 'bounds': {}},
          if (trail != null) 'globalBreakevenTrail': trail,
          if (manualTpGuard != null) 'manualTpGuard': manualTpGuard,
          'activeRescues': 0,
          'persisted': true,
          'timestamp': 1735689600000,
        },
        accountId: accountId,
        timestamp: 1735689600000,
      ),
    );
  }

  /// The bridge's answer when a command passed every guard but reached no
  /// MT5 terminal (`wsServer.ts`'s TERMINAL_NOT_CONNECTED).
  void emitTerminalNotConnected() {
    _msgs.add(
      const BridgeErrorMessage(
        code: 'TERMINAL_NOT_CONNECTED',
        detail: 'No MT5 terminal is connected',
        timestamp: 1735689600000,
      ),
    );
  }

  Future<void> disposeFake() async {
    await _status.close();
    await _msgs.close();
    await _err.close();
    await _latency.close();
  }
}

/// EA_CONFIG's `globalBreakevenTrail` group, as RescueHedge.mqh emits it.
Map<String, Object?> _trailGroup({
  bool enabled = true,
  double step = 5,
  double distance = 0,
  String coverage = 'ALL',
}) =>
    {
      'effective': {'enabled': enabled, 'stepPips': step, 'distancePips': distance, 'coverage': coverage},
      'seed': {'enabled': false, 'stepPips': 5, 'distancePips': 0, 'coverage': 'ALL'},
      'settable': ['enabled', 'stepPips', 'distancePips', 'coverage'],
      'bounds': {
        'stepPips': {'min': 0.1, 'max': 1000},
        'distancePips': {'min': 0, 'max': 10000},
      },
    };

/// EA_CONFIG's `manualTpGuard` group (mt5_ea/ManualTpGuard.mqh).
Map<String, Object?> _tpGuardGroup({bool enabled = true, String mode = 'PIPS', double pips = 20, double money = 50}) => {
      'effective': {'enabled': enabled, 'mode': mode, 'pips': pips, 'money': money},
      'seed': {'enabled': false, 'mode': 'PIPS', 'pips': 20, 'money': 50},
      'settable': ['enabled', 'mode', 'pips', 'money'],
      'bounds': {
        'pips': {'min': 1, 'max': 1000},
        'money': {'min': 1, 'max': 100000},
      },
    };

Map<String, Object?> _position({required int ticket, required String symbol, bool isManaged = true}) => {
      'ticket': ticket,
      'orderId': isManaged ? 'grid-1' : '',
      'tranche': 'Grid-L0',
      'symbol': symbol,
      'floatingPnl': -10.0,
      'swap': 0.0,
      'commission': 0.0,
      'direction': 'BUY',
      'volume': 0.10,
      'openPrice': 1.2000,
      'sl': 1.1900,
      'isManaged': isManaged,
      if (!isManaged) 'magic': 0,
    };

void main() {
  late _FakeWebSocketService fake;

  // The classic layout is pinned here: the new design is the default now, and
  // these tests exercise the blocks both designs share through the classic
  // ones. The new design has its own group at the bottom.
  const classic = {'feature_new_design_v2': false};

  setUp(() {
    SharedPreferences.setMockInitialValues(classic);
    fake = _FakeWebSocketService();
  });

  tearDown(() async {
    await fake.disposeFake();
  });

  Future<void> pump(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 3000));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [webSocketServiceProvider.overrideWithValue(fake)],
        child: const MaterialApp(home: Scaffold(body: DashboardTab())),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('account hub', () {
    testWidgets('no accounts: one waiting card stands in for the whole tab', (tester) async {
      await pump(tester);

      expect(find.text('Waiting for a connected account...'), findsOneWidget);
      // A screen of dashes helps nobody -- the glance blocks stay off until
      // there is something to put in them.
      expect(find.text('EQUITY'), findsNothing);
      expect(find.text('DRAWDOWN USED'), findsNothing);
      expect(find.text('Automation'), findsNothing);
    });

    testWidgets('one account: no hub, because there is no choice to make', (tester) async {
      await pump(tester);
      fake.emitAccountInfo(accountId: 'acct-1');
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('account-row-acct-1')), findsNothing);
      // The hero is what states this account's figures instead.
      expect(find.text('EQUITY'), findsOneWidget);
    });

    testWidgets('two accounts: every account in one VERTICAL list, none cut off', (tester) async {
      await pump(tester);
      fake.emitAccountInfo(accountId: 'acct-1');
      fake.emitAccountInfo(accountId: 'acct-2', balance: 5000, equity: 5100);
      await tester.pumpAndSettle();

      final first = find.byKey(const ValueKey('account-row-acct-1'));
      final second = find.byKey(const ValueKey('account-row-acct-2'));
      expect(first, findsOneWidget);
      expect(second, findsOneWidget);
      // Stacked, full width -- not a horizontal strip that scrolls accounts
      // off the edge.
      expect(tester.getTopLeft(second).dy, greaterThan(tester.getBottomLeft(first).dy - 1));
      expect(tester.getSize(first).width, tester.getSize(second).width);
      expect(find.byType(ListView), findsNothing, reason: 'no nested scroller for the accounts');
    });

    testWidgets('tapping an account row selects it', (tester) async {
      await pump(tester);
      fake.emitAccountInfo(accountId: 'acct-1');
      fake.emitAccountInfo(accountId: 'acct-2', balance: 5000, equity: 5100);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('account-row-acct-2')));
      await tester.pumpAndSettle();
      expect(find.text('Showing on every tab'), findsOneWidget);
      expect(find.text(r'$5,100.00'), findsWidgets);
    });
  });

  group('unknown drawdown is not a drawdown of zero', () {
    testWidgets('renders -- in the neutral token, never the positive one', (tester) async {
      await pump(tester);
      fake.emitAccountInfo(accountId: 'acct-1');
      await tester.pumpAndSettle();

      // No REGIME_SNAPSHOT has arrived, so there is no risk reading.
      final ring = tester.widget<RingProgressChart>(find.byType(RingProgressChart));
      expect(ring.rings, hasLength(1), reason: 'the bogus 1000%-scale margin ring is gone');
      expect(
        ring.rings.first.color,
        AppTokens.dark.textSecondary,
        reason: 'an unreported drawdown must read as unknown, not as healthy',
      );
      expect(ring.rings.first.color, isNot(AppTokens.dark.positive));

      expect(find.text('DRAWDOWN USED'), findsOneWidget);
      expect(find.text('--'), findsWidgets);
      expect(find.text('Waiting on the bridge for this account\'s risk read.'), findsOneWidget);
    });

    testWidgets('a low reported drawdown does read as healthy', (tester) async {
      await pump(tester);
      fake.emitAccountInfo(accountId: 'acct-1');
      fake.emitRegimeSnapshot(used: 2.5, max: 10);
      await tester.pumpAndSettle();

      final ring = tester.widget<RingProgressChart>(find.byType(RingProgressChart));
      expect(ring.rings.first.color, AppTokens.dark.positive);
      expect(find.text('2.5% of 10%'), findsOneWidget);
      expect(find.text('7.5%'), findsOneWidget); // headroom, in the ring's hole
    });

    testWidgets('a drawdown near its ceiling reads as negative', (tester) async {
      await pump(tester);
      fake.emitAccountInfo(accountId: 'acct-1');
      fake.emitRegimeSnapshot(used: 8.0, max: 10);
      await tester.pumpAndSettle();

      final ring = tester.widget<RingProgressChart>(find.byType(RingProgressChart));
      expect(ring.rings.first.color, AppTokens.dark.negative);
    });

    testWidgets('the Dashboard asks for its own risk read once exposure is known', (tester) async {
      await pump(tester);
      fake.emitConnected();
      fake.emitAccountInfo(accountId: 'acct-1');
      fake.emitExposure(
        entries: [
          {'symbol': 'GBPUSD', 'openLots': 0.1, 'pendingLots': 0.0, 'activeRiskUsd': 40.0},
          // The most money is riding on this one, so this is what the risk
          // read should be asked about.
          {'symbol': 'EURUSD', 'openLots': 0.5, 'pendingLots': 0.0, 'activeRiskUsd': 250.0},
        ],
      );
      await tester.pumpAndSettle();

      // The watchdog drives this, so let a tick elapse.
      await tester.pump(const Duration(seconds: 2));

      expect(
        fake.regimeRequests,
        isNotEmpty,
        reason: 'the drawdown ring used to stay blank until the trader visited Execution',
      );
      expect(fake.regimeRequests.first['symbol'], 'EURUSD');
    });

    testWidgets('asks for nothing while no symbol is known', (tester) async {
      await pump(tester);
      fake.emitConnected();
      fake.emitAccountInfo(accountId: 'acct-1');
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 2));

      // Guessing a symbol would produce a risk figure for a market this
      // account has nothing riding on. The ring stays honestly blank instead.
      expect(fake.regimeRequests, isEmpty);
    });
  });

  group('every figure appears exactly once', () {
    testWidgets('balance and equity are stated in the hero and nowhere else', (tester) async {
      await pump(tester);
      fake.emitAccountInfo(accountId: 'acct-1', balance: 10000, equity: 9800);
      await tester.pumpAndSettle();

      expect(find.text('EQUITY'), findsOneWidget);
      expect(find.text('BALANCE'), findsOneWidget);
      // Both now go through formatMoney, so they carry the account's own
      // symbol and grouped thousands. Balance previously rendered as a bare
      // "10000.00" with no currency on it at all, while equity next to it
      // spelled out the code -- two figures, two conventions, one card.
      expect(find.text(r'$9,800.00'), findsOneWidget);
      expect(find.text(r'$10,000.00'), findsOneWidget);

      // The old LiveMetricsPanel's tiles, and the spread reading that belongs
      // on Execution with the ticket it affects.
      expect(find.text('Balance'), findsNothing);
      expect(find.text('Equity'), findsNothing);
      expect(find.text('Spread'), findsNothing);

      // The broker name had a titled card of its own; the AppBar dropdown
      // already carries it.
      expect(find.text('Account Profile'), findsNothing);
    });
  });

  group('working set', () {
    testWidgets('counts EA-owned and hand-opened positions separately', (tester) async {
      await pump(tester);
      fake.emitAccountInfo(accountId: 'acct-1');
      fake.emitBasket(
        positions: [
          _position(ticket: 1, symbol: 'EURUSD'),
          _position(ticket: 2, symbol: 'GBPUSD'),
          _position(ticket: 3, symbol: 'AUDUSD', isManaged: false),
        ],
      );
      await tester.pumpAndSettle();

      // PANIC only ever reaches the EA's own positions, so a single merged
      // count would overstate what "close everything" closes.
      expect(find.text('EA POSITIONS'), findsOneWidget);
      expect(find.text('HAND-OPENED'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);
    });

    testWidgets('says so plainly when nothing is open', (tester) async {
      await pump(tester);
      fake.emitAccountInfo(accountId: 'acct-1');
      fake.emitBasket();
      await tester.pumpAndSettle();

      expect(find.text('Nothing open and nothing resting.'), findsOneWidget);
    });

    testWidgets('marks the hand-opened count as a floor when the EA truncated its frame', (tester) async {
      await pump(tester);
      fake.emitAccountInfo(accountId: 'acct-1');
      // The EA caps how many unmanaged positions one BASKET_STATUS frame
      // reports (InpMaxUnmanagedReported) -- an account with more hand-opened
      // positions than that still only sends this many, flagged truncated.
      fake.emitBasket(
        positions: [_position(ticket: 1, symbol: 'AUDUSD', isManaged: false)],
        unmanagedTruncated: true,
      );
      await tester.pumpAndSettle();

      // A bare "1" would read as the whole truth; the EA said there is more.
      expect(find.text('1+'), findsOneWidget);
    });
  });

  group('phone width', () {
    testWidgets('the default layout fits a 360px phone with no overflow', (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 2400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [webSocketServiceProvider.overrideWithValue(fake)],
          child: const MaterialApp(home: Scaffold(body: DashboardTab())),
        ),
      );
      fake.emitAccountInfo(accountId: 'acct-1');
      fake.emitAccountInfo(accountId: 'acct-2', balance: 5000, equity: 5100);
      fake.emitBasket(positions: [
        _position(ticket: 1, symbol: 'AUDUSD'),
        _position(ticket: 2, symbol: 'EURUSD', isManaged: false),
      ]);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('EQUITY'), findsOneWidget);
      expect(find.text('DRAWDOWN USED'), findsOneWidget);
      expect(find.text('EA POSITIONS'), findsOneWidget);
    });
  });

  group('exposure by symbol', () {
    // Exposure is an opt-in block (not one of the Dashboard's essentials),
    // so these tests add it the way a trader would -- via a saved layout.
    setUp(() {
      final layout = BlockLayout.defaults(kDashboardScreen.specs);
      SharedPreferences.setMockInitialValues({
        ...classic,
        'ui_layout_dashboard_v1': jsonEncode(
          BlockLayout([
            for (final e in layout.entries) e.id == DashboardBlocks.exposure ? e.copyWith(visible: true) : e,
          ]).toJson(),
        ),
      });
    });

    testWidgets('is not on the Dashboard out of the box', (tester) async {
      SharedPreferences.setMockInitialValues(classic);
      await pump(tester);
      fake.emitAccountInfo(accountId: 'acct-1');
      await tester.pumpAndSettle();
      expect(find.text('EXPOSURE BY SYMBOL'), findsNothing);
    });

    testWidgets('warns that totals are a floor when the EA truncated its frame', (tester) async {
      await pump(tester);
      fake.emitAccountInfo(accountId: 'acct-1');
      // SYMBOL_EXPOSURE is bridge-derived from the SAME BASKET_STATUS frame
      // the hand-opened count reads, so a truncated frame under-reports lots
      // and $ at risk here too -- not just the count card above.
      fake.emitBasket(
        positions: [_position(ticket: 1, symbol: 'AUDUSD', isManaged: false)],
        unmanagedTruncated: true,
      );
      fake.emitExposure(entries: [
        {'symbol': 'AUDUSD', 'openLots': 0.5, 'pendingLots': 0.0, 'activeRiskUsd': 10.0},
      ]);
      await tester.pumpAndSettle();

      expect(find.text('10+ at risk'), findsOneWidget);
      expect(
        find.text('Some hand-opened positions are not counted here — see the Positions tab.'),
        findsOneWidget,
      );
    });

    testWidgets('states totals plainly when nothing was truncated', (tester) async {
      await pump(tester);
      fake.emitAccountInfo(accountId: 'acct-1');
      fake.emitBasket(positions: [_position(ticket: 1, symbol: 'AUDUSD', isManaged: false)]);
      fake.emitExposure(entries: [
        {'symbol': 'AUDUSD', 'openLots': 0.5, 'pendingLots': 0.0, 'activeRiskUsd': 10.0},
      ]);
      await tester.pumpAndSettle();

      expect(find.text('10 at risk'), findsOneWidget);
      expect(
        find.text('Some hand-opened positions are not counted here — see the Positions tab.'),
        findsNothing,
      );
    });
  });

  group('automation', () {
    testWidgets('all four switches live in one card and are disabled while disconnected', (tester) async {
      await pump(tester);
      fake.emitAccountInfo(accountId: 'acct-1');
      await tester.pumpAndSettle();

      expect(find.text('Automation'), findsOneWidget);
      expect(find.text('Global Basket Breakeven'), findsOneWidget);
      expect(find.text('Trail Past Breakeven'), findsOneWidget);
      expect(find.text('Manual TP Guard'), findsOneWidget);
      expect(find.text('Auto-Strategy'), findsOneWidget);

      final switches = tester.widgetList<Switch>(find.byType(Switch)).toList();
      expect(switches, hasLength(4));
      for (final s in switches) {
        expect(s.onChanged, isNull, reason: 'nothing to arm without a connection');
        expect(s.value, isFalse);
      }
    });

    testWidgets('switches become operable once connected, except the trail while its lock is off', (tester) async {
      await pump(tester);
      fake.emitConnected();
      fake.emitAccountInfo(accountId: 'acct-1');
      await tester.pumpAndSettle();

      // Order matches the card: Global Basket Breakeven, Trail Past
      // Breakeven, Manual TP Guard, Auto-Strategy.
      final switches = tester.widgetList<Switch>(find.byType(Switch)).toList();
      expect(switches, hasLength(4));
      expect(switches[0].onChanged, isNotNull);
      expect(
        switches[1].onChanged,
        isNull,
        reason: 'the trail only extends an already-armed breakeven lock, which is still off here',
      );
      expect(
        switches[2].onChanged,
        isNull,
        reason: 'the TP Guard is only operable once the EA has reported it in an EA_CONFIG',
      );
      expect(switches[3].onChanged, isNotNull);
    });

    // The card rendering was covered; the card *doing* anything was not.
    // Both switches gate real EA behaviour -- Auto-Strategy is the master
    // gate over every autonomous entry path in BridgeEA.mq5's OnTick -- so
    // a toggle that quietly stopped reaching the wire would be invisible.
    testWidgets('flipping a switch puts its command on the wire', (tester) async {
      await pump(tester);
      fake.emitConnected();
      fake.emitAccountInfo(accountId: 'acct-1');
      await tester.pumpAndSettle();

      await tester.tap(find.byType(Switch).last);
      await tester.pumpAndSettle();
      expect(fake.automationCommands, ['ENABLE_AUTO_STRATEGY']);

      await tester.tap(find.byType(Switch).first);
      await tester.pumpAndSettle();
      expect(fake.automationCommands, ['ENABLE_AUTO_STRATEGY', 'SET_GLOBAL_BREAKEVEN']);
    });

    testWidgets('the EA disagreeing wins over the optimistic flip', (tester) async {
      await pump(tester);
      fake.emitConnected();
      fake.emitAccountInfo(accountId: 'acct-1');
      await tester.pumpAndSettle();

      await tester.tap(find.byType(Switch).last);
      await tester.pumpAndSettle();
      expect(tester.widgetList<Switch>(find.byType(Switch)).last.value, isTrue);

      // The EA reports it never armed -- e.g. the command raced a restart.
      fake.emitAutoStrategyStatus(active: false);
      await tester.pumpAndSettle();

      expect(tester.widgetList<Switch>(find.byType(Switch)).last.value, isFalse);
      expect(find.text('Off'), findsNWidgets(2));
    });

    // `connected` is WebSocket-to-*bridge* status only. With the bridge up
    // but no MT5 terminal attached the frame is accepted, the optimistic
    // write lands, and the AUTO_STRATEGY_STATUS that would correct it can
    // never arrive -- so the card claimed autonomous entry was armed when
    // the EA had received nothing at all.
    testWidgets('an undelivered command rolls the switch back off', (tester) async {
      await pump(tester);
      fake.emitConnected();
      fake.emitAccountInfo(accountId: 'acct-1');
      await tester.pumpAndSettle();

      await tester.tap(find.byType(Switch).last);
      await tester.pumpAndSettle();
      expect(tester.widgetList<Switch>(find.byType(Switch)).last.value, isTrue);

      fake.emitTerminalNotConnected();
      await tester.pumpAndSettle();

      expect(
        tester.widgetList<Switch>(find.byType(Switch)).last.value,
        isFalse,
        reason: 'nothing reached an EA, so nothing is armed',
      );
    });

    testWidgets('a rejection after the EA confirmed does not undo the EA', (tester) async {
      await pump(tester);
      fake.emitConnected();
      fake.emitAccountInfo(accountId: 'acct-1');
      await tester.pumpAndSettle();

      await tester.tap(find.byType(Switch).last);
      fake.emitAutoStrategyStatus(active: true);
      await tester.pumpAndSettle();

      // A later, unrelated command fails to reach a terminal. The confirmed
      // Auto-Strategy state must survive it -- the revert only ever undoes
      // an optimistic write no EA has spoken to.
      fake.emitTerminalNotConnected();
      await tester.pumpAndSettle();

      expect(tester.widgetList<Switch>(find.byType(Switch)).last.value, isTrue);
    });

    group('trail coverage (All legs / Half)', () {
      SegmentedButton<BreakevenTrailCoverage> selector(WidgetTester tester) =>
          tester.widget<SegmentedButton<BreakevenTrailCoverage>>(find.byKey(const Key('breakevenTrailCoverage')));

      testWidgets('defaults to All legs and is inert until the trail is armed', (tester) async {
        await pump(tester);
        fake.emitConnected();
        fake.emitAccountInfo(accountId: 'acct-1');
        await tester.pumpAndSettle();

        expect(find.text('All legs'), findsOneWidget);
        expect(find.text('Half'), findsOneWidget);
        expect(selector(tester).selected, {BreakevenTrailCoverage.all});
        expect(selector(tester).onSelectionChanged, isNull, reason: 'breakeven and trail are both off');

        // Breakeven on, trail still off: still inert.
        fake.emitBasket(extra: {'breakevenEnabled': true});
        await tester.pumpAndSettle();
        expect(selector(tester).onSelectionChanged, isNull, reason: 'the trail itself is off');

        fake.emitBasket(extra: {'breakevenEnabled': true, 'breakevenTrailEnabled': true});
        await tester.pumpAndSettle();
        expect(selector(tester).onSelectionChanged, isNotNull);
      });

      testWidgets('choosing Half sends coverage without disarming the trail', (tester) async {
        await pump(tester);
        fake.emitConnected();
        fake.emitAccountInfo(accountId: 'acct-1');
        fake.emitBasket(extra: {'breakevenEnabled': true, 'breakevenTrailEnabled': true});
        await tester.pumpAndSettle();

        await tester.tap(find.text('Half'));
        await tester.pumpAndSettle();

        expect(fake.trailPayloads, [
          {'enabled': true, 'coverage': 'HALF'},
        ]);
        expect(selector(tester).selected, {BreakevenTrailCoverage.half});
        expect(find.textContaining('oldest half of each pair'), findsOneWidget);
      });

      testWidgets('the EA reporting its coverage wins over the optimistic pick', (tester) async {
        await pump(tester);
        fake.emitConnected();
        fake.emitAccountInfo(accountId: 'acct-1');
        fake.emitBasket(extra: {'breakevenEnabled': true, 'breakevenTrailEnabled': true});
        await tester.pumpAndSettle();

        await tester.tap(find.text('Half'));
        await tester.pumpAndSettle();
        expect(selector(tester).selected, {BreakevenTrailCoverage.half});

        fake.emitBasket(extra: {
          'breakevenEnabled': true,
          'breakevenTrailEnabled': true,
          'breakevenTrailCoverage': 'ALL',
        });
        await tester.pumpAndSettle();
        expect(selector(tester).selected, {BreakevenTrailCoverage.all});
      });
    });

    // From EA 3.90 the trail is also written from Settings (SET_EA_CONFIG),
    // and EA_CONFIG is the one frame that still arrives while nothing is open
    // -- BASKET_STATUS goes quiet then. The Dashboard row must follow it, or
    // its All/Half tap would re-send a stale on/off that the EA now saves.
    group('trail state from EA_CONFIG', () {
      Switch trailSwitch(WidgetTester tester) => tester.widgetList<Switch>(find.byType(Switch)).toList()[1];
      SegmentedButton<BreakevenTrailCoverage> selector(WidgetTester tester) =>
          tester.widget<SegmentedButton<BreakevenTrailCoverage>>(find.byKey(const Key('breakevenTrailCoverage')));

      testWidgets('a Settings change shows on the Dashboard without a BASKET_STATUS', (tester) async {
        await pump(tester);
        fake.emitConnected();
        fake.emitAccountInfo(accountId: 'acct-1');
        fake.emitBasket(extra: {'breakevenEnabled': true});
        await tester.pumpAndSettle();
        expect(trailSwitch(tester).value, isFalse);

        fake.emitEaConfig(trail: _trailGroup(enabled: true, coverage: 'HALF'));
        await tester.pumpAndSettle();

        expect(trailSwitch(tester).value, isTrue);
        expect(selector(tester).selected, {BreakevenTrailCoverage.half});
        // ...so an All/Half tap now re-sends the trail's REAL on/off.
        await tester.tap(find.text('All legs'));
        await tester.pumpAndSettle();
        expect(fake.trailPayloads.single, {'enabled': true, 'coverage': 'ALL'});
      });

      testWidgets('a frame from an older EA, without the group, leaves the trail alone', (tester) async {
        await pump(tester);
        fake.emitConnected();
        fake.emitAccountInfo(accountId: 'acct-1');
        fake.emitBasket(extra: {'breakevenEnabled': true, 'breakevenTrailEnabled': true});
        await tester.pumpAndSettle();

        fake.emitEaConfig();
        await tester.pumpAndSettle();
        expect(trailSwitch(tester).value, isTrue);
      });

      testWidgets('a trail toggle the EA confirmed survives a later undelivered command', (tester) async {
        await pump(tester);
        fake.emitConnected();
        fake.emitAccountInfo(accountId: 'acct-1');
        fake.emitBasket(extra: {'breakevenEnabled': true});
        await tester.pumpAndSettle();

        await tester.tap(find.byType(Switch).at(1));
        await tester.pumpAndSettle();
        expect(fake.automationCommands, ['SET_GLOBAL_BREAKEVEN_TRAIL']);
        // The EA (3.90) answers the toggle with an EA_CONFIG: confirmed.
        fake.emitEaConfig(trail: _trailGroup(enabled: true));
        await tester.pumpAndSettle();

        fake.emitTerminalNotConnected();
        await tester.pumpAndSettle();
        expect(trailSwitch(tester).value, isTrue, reason: 'the EA confirmed and saved it');
      });

      testWidgets('it says nothing about Auto-Strategy: an undelivered toggle there still rolls back', (tester) async {
        await pump(tester);
        fake.emitConnected();
        fake.emitAccountInfo(accountId: 'acct-1');
        await tester.pumpAndSettle();

        await tester.tap(find.byType(Switch).last);
        await tester.pumpAndSettle();
        expect(tester.widgetList<Switch>(find.byType(Switch)).last.value, isTrue);

        // An EA_CONFIG from the same account (another client's Settings
        // write, say) confirms only the trail.
        fake.emitEaConfig(trail: _trailGroup(enabled: false));
        await tester.pumpAndSettle();

        fake.emitTerminalNotConnected();
        await tester.pumpAndSettle();
        expect(tester.widgetList<Switch>(find.byType(Switch)).last.value, isFalse);
      });

      testWidgets('the row names the step and distance the EA reports, and where to change them', (tester) async {
        await pump(tester);
        fake.emitConnected();
        fake.emitAccountInfo(accountId: 'acct-1');
        // BASKET_STATUS's step is the older source; EA_CONFIG's wins.
        fake.emitBasket(extra: {'breakevenEnabled': true, 'breakevenTrailEnabled': true, 'breakevenTrailStepPips': 5});
        fake.emitEaConfig(trail: _trailGroup(step: 7.5, distance: 15));
        await tester.pumpAndSettle();

        expect(find.textContaining('every 7.5 pips of further favorable movement'), findsOneWidget);
        expect(find.textContaining('Kept 15 pips (plus fees) behind price.'), findsOneWidget);
        expect(find.textContaining('Step and distance: tap Edit.'), findsOneWidget);

        // A distance of 0 is the original trail and is not mentioned.
        fake.emitEaConfig(trail: _trailGroup(step: 7.5));
        await tester.pumpAndSettle();
        expect(find.textContaining('behind price'), findsNothing);
      });
    });
  });

  group('manual TP guard row', () {
    testWidgets('shows what the EA reports and sends only `enabled` after a confirm', (tester) async {
      await pump(tester);
      fake.emitConnected();
      fake.emitAccountInfo(accountId: 'acct-1');
      fake.emitEaConfig(manualTpGuard: _tpGuardGroup(enabled: false));
      await tester.pumpAndSettle();

      expect(find.textContaining('keep whatever TP you set'), findsOneWidget);
      final tpSwitch = find.byType(Switch).at(2);
      expect(tester.widget<Switch>(tpSwitch).onChanged, isNotNull);

      await tester.tap(tpSwitch);
      await tester.pumpAndSettle();
      expect(fake.eaConfigPayloads, isEmpty, reason: 'nothing is sent before the confirm');

      await tester.tap(find.byKey(const Key('manualTpGuardConfirm')));
      await tester.pumpAndSettle();
      expect(fake.eaConfigPayloads, hasLength(1));
      expect(fake.eaConfigPayloads.single['manualTpGuard'], {'enabled': true});
      expect(
        tester.widget<Switch>(tpSwitch).value,
        isFalse,
        reason: 'no optimistic flip: the switch follows the EA_CONFIG echo',
      );

      fake.emitEaConfig(manualTpGuard: _tpGuardGroup(enabled: true, pips: 20));
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(tpSwitch).value, isTrue);
      expect(find.textContaining('20 pips TP'), findsOneWidget);
    });

    testWidgets('cancelling the confirm sends nothing', (tester) async {
      await pump(tester);
      fake.emitConnected();
      fake.emitAccountInfo(accountId: 'acct-1');
      fake.emitEaConfig(manualTpGuard: _tpGuardGroup(enabled: false));
      await tester.pumpAndSettle();

      await tester.tap(find.byType(Switch).at(2));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(fake.eaConfigPayloads, isEmpty);
    });
  });

  group('automation edit', () {
    testWidgets('Edit opens that feature\'s own settings in a sheet', (tester) async {
      await pump(tester);
      fake.emitConnected();
      fake.emitAccountInfo(accountId: 'acct-1');
      fake.emitEaConfig(trail: _trailGroup(), manualTpGuard: _tpGuardGroup());
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('automationEdit-Manual TP Guard')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('automationEditSheet')), findsOneWidget);
    });

    testWidgets('Auto-Strategy offers Info, not Edit: it has nothing to tune', (tester) async {
      await pump(tester);
      fake.emitAccountInfo(accountId: 'acct-1');
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('automationEdit-Auto-Strategy')));
      await tester.pumpAndSettle();
      expect(find.textContaining('no settings of its own'), findsOneWidget);
    });
  });

  group('bank partial', () {
    testWidgets('defaults to 50% and sends SCALE_OUT only after a confirm', (tester) async {
      await pump(tester);
      fake.emitConnected();
      fake.emitAccountInfo(accountId: 'acct-1');
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('bankPartialSubmit')));
      await tester.pumpAndSettle();
      expect(fake.scaleOutPayloads, isEmpty);

      await tester.tap(find.text('Scale Out').last);
      await tester.pumpAndSettle();
      expect(fake.scaleOutPayloads.single['percent'], 50);
    });

    testWidgets('a chosen preset is what gets sent, and disconnected disables the button', (tester) async {
      await pump(tester);
      fake.emitAccountInfo(accountId: 'acct-1');
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(find.byKey(const Key('bankPartialSubmit'))).onPressed, isNull);

      fake.emitConnected();
      await tester.pumpAndSettle();
      await tester.tap(find.text('75%'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('bankPartialSubmit')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Scale Out').last);
      await tester.pumpAndSettle();
      expect(fake.scaleOutPayloads.single['percent'], 75);
    });
  });

  group('live monitor', () {
    testWidgets('groups open legs by tranche with their P&L; VWAP is a dash until known', (tester) async {
      await pump(tester);
      fake.emitAccountInfo(accountId: 'acct-1');
      fake.emitBasket(positions: [
        {..._position(ticket: 1, symbol: 'XAUUSD'), 'tranche': 'A-Scalp', 'floatingPnl': 10.0},
        {..._position(ticket: 2, symbol: 'XAUUSD'), 'tranche': 'A-Scalp', 'floatingPnl': 5.0},
        {..._position(ticket: 3, symbol: 'XAUUSD'), 'tranche': 'C-Runner', 'floatingPnl': 20.0},
      ]);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('liveMonitorTranche-A')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const Key('liveMonitorTranche-A')), matching: find.text('2 legs')), findsOneWidget);
      expect(find.byKey(const Key('liveMonitorTranche-B')), findsNothing);
      expect(find.descendant(of: find.byKey(const Key('liveMonitorTranche-C')), matching: find.text('1 leg')), findsOneWidget);
      expect(find.text('VWAP —'), findsOneWidget);
    });

    testWidgets('says so when no EA positions are open', (tester) async {
      await pump(tester);
      fake.emitAccountInfo(accountId: 'acct-1');
      fake.emitBasket();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('liveMonitorEmpty')), findsOneWidget);
    });
  });

  group('quick trade', () {
    testWidgets('refuses an order with no stop loss and sends nothing', (tester) async {
      await pump(tester);
      fake.emitConnected();
      fake.emitAccountInfo(accountId: 'acct-1');
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.byKey(const Key('quickTradeBuy')));
      await tester.tap(find.byKey(const Key('quickTradeBuy')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('quickTradeError')), findsOneWidget);
      expect(find.byKey(const Key('quickTradeConfirm')), findsNothing, reason: 'no confirm for an invalid order');
    });

    testWidgets('Buy and Sell are disabled while disconnected', (tester) async {
      await pump(tester);
      fake.emitAccountInfo(accountId: 'acct-1');
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(find.byKey(const Key('quickTradeBuy'))).onPressed, isNull);
      expect(tester.widget<FilledButton>(find.byKey(const Key('quickTradeSell'))).onPressed, isNull);
    });
  });

  group('new design (default-on flag)', () {
    Future<void> pumpExperimental(WidgetTester tester, {required bool on}) async {
      SharedPreferences.setMockInitialValues({'feature_new_design_v2': on});
      await tester.binding.setSurfaceSize(const Size(1000, 3000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [webSocketServiceProvider.overrideWithValue(fake)],
          child: const MaterialApp(home: Scaffold(body: DashboardTab())),
        ),
      );
      await tester.pump();
      fake.emitAccountInfo(accountId: 'acct-1');
      fake.emitBasket(positions: [_position(ticket: 1, symbol: 'EURUSD')]);
      await tester.pumpAndSettle();
    }

    testWidgets('flag on swaps in the experimental layout', (tester) async {
      await pumpExperimental(tester, on: true);
      expect(find.byKey(const Key('exp_hero')), findsOneWidget);
      expect(find.byKey(const Key('exp_risk')), findsOneWidget);
      expect(find.byKey(const Key('exp_positions')), findsOneWidget);
      expect(find.text('EURUSD'), findsOneWidget);
    });

    testWidgets('flag on keeps Breakeven, Trail, Manual TP Guard and Auto-Strategy', (tester) async {
      await pumpExperimental(tester, on: true);
      expect(find.text('Automation'), findsOneWidget);
      expect(find.text('Global Basket Breakeven'), findsOneWidget);
      expect(find.text('Trail Past Breakeven'), findsOneWidget);
      expect(find.text('Manual TP Guard'), findsOneWidget);
      expect(find.text('Auto-Strategy'), findsOneWidget);
    });

    testWidgets('flag on keeps the other Dashboard blocks', (tester) async {
      await pumpExperimental(tester, on: true);
      expect(find.byKey(const Key('block-quick_trade')), findsOneWidget);
      expect(find.byKey(const Key('block-bank_partial')), findsOneWidget);
    });

    testWidgets('the default positions card counts hand-opened trades instead of saying "Nothing open."',
        (tester) async {
      await pumpExperimental(tester, on: true);
      // Only a hand-opened position: the card used to count EA legs only.
      fake.emitBasket(positions: [_position(ticket: 9, symbol: 'GBPUSD', isManaged: false)]);
      await tester.pumpAndSettle();

      final card = find.byKey(const Key('exp_positions'));
      expect(find.descendant(of: card, matching: find.text('Nothing open.')), findsNothing);
      expect(find.descendant(of: card, matching: find.text('1')), findsOneWidget);
      expect(find.descendant(of: card, matching: find.textContaining('Hand-opened 1')), findsOneWidget);
    });

    testWidgets('the default positions card says nothing open only when nothing is open or resting',
        (tester) async {
      await pumpExperimental(tester, on: true);
      fake.emitBasket();
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: find.byKey(const Key('exp_positions')), matching: find.text('Nothing open and nothing resting.')),
        findsOneWidget,
      );
    });

    testWidgets('flag off keeps the classic block layout', (tester) async {
      await pumpExperimental(tester, on: false);
      expect(find.byKey(const Key('exp_hero')), findsNothing);
    });
  });
}
