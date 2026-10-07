import 'package:android_app/core/models/basket_status.dart';
import 'package:android_app/core/models/ea_config.dart';
import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/core/models/set_ea_config.dart';
import 'package:android_app/features/positions/widgets/unmanaged_position_card.dart';
import 'package:android_app/features/settings/widgets/manual_risk_guard_section.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _rescueValues() => {
      'maxConcurrent': 3,
      'defaultHedgeRatio': 1.0,
      'defaultHedgeSlDistance': 15.0,
      'defaultHarvest': 25.0,
      'rehedgeUsd': 7.5,
      'maxCyclesCeiling': 10,
      'maxHedgesCeiling': 12,
      'maxLossMoney': 50.0,
    };

Map<String, dynamic> _eaConfig({Map<String, dynamic>? manualRiskGuard}) => {
      'rescue': {'effective': _rescueValues(), 'seed': _rescueValues(), 'settable': <String>[], 'bounds': {}},
      if (manualRiskGuard != null) 'manualRiskGuard': manualRiskGuard,
      'activeRescues': 0,
      'persisted': true,
      'timestamp': 1,
    };

Map<String, dynamic> _position({
  required int ticket,
  String symbol = 'XAUUSD',
  String direction = 'BUY',
  double volume = 0.01,
  double openPrice = 2350,
  double sl = 0,
  int magic = 0,
  bool isManaged = false,
}) =>
    {
      'ticket': ticket,
      'orderId': '',
      'tranche': '',
      'symbol': symbol,
      'direction': direction,
      'volume': volume,
      'floatingPnl': 0.0,
      'swap': 0.0,
      'commission': 0.0,
      'sl': sl,
      'tp': 0,
      'openPrice': openPrice,
      'currentPrice': openPrice,
      'isManaged': isManaged,
      'magic': magic,
    };

void main() {
  group('EA_CONFIG manualRiskGuard', () {
    test('parses effective/seed/settable/bounds', () {
      final config = EaConfigPayload.fromJson(_eaConfig(manualRiskGuard: {
        'effective': {'enabled': true, 'riskPercent': 1.5},
        'seed': {'enabled': false, 'riskPercent': 1.0},
        'settable': ['enabled', 'riskPercent'],
        'bounds': {
          'riskPercent': {'min': 0.1, 'max': 10},
        },
      }))!;
      expect(config.manualRiskGuardEffective!.enabled, isTrue);
      expect(config.manualRiskGuardEffective!.riskPercent, 1.5);
      expect(config.manualRiskGuardSeed!.enabled, isFalse);
      expect(config.isManualRiskGuardSettable('riskPercent'), isTrue);
      expect(config.manualRiskGuardBounds['riskPercent']!.max, 10);
    });

    test('an EA build without the group reads as "not reported", not "off"', () {
      final config = EaConfigPayload.fromJson(_eaConfig())!;
      expect(config.manualRiskGuardEffective, isNull);
      expect(config.manualRiskGuardSettable, isEmpty);
    });

    test('reads the per-guard virtual switch, absent as off', () {
      expect(
        EaManualRiskGuardConfigValues.fromJson({'enabled': true, 'riskPercent': 1, 'virtual': true})!.virtual,
        isTrue,
      );
      // An EA build older than the switch: still parsed, read as off.
      expect(EaManualRiskGuardConfigValues.fromJson({'enabled': true, 'riskPercent': 1})!.virtual, isFalse);
    });

    test('a half-reported group is not trusted', () {
      expect(EaManualRiskGuardConfigValues.fromJson({'enabled': true}), isNull);
      expect(EaManualRiskGuardConfigValues.fromJson({'riskPercent': 1}), isNull);
    });
  });

  group('SET_EA_CONFIG manualRiskGuard payload', () {
    test('sends only what changed', () {
      expect(
        SetEaConfigPayload.manualRiskGuard(requestId: 'mrg-1', enabled: true).toJson(),
        {
          'requestId': 'mrg-1',
          'manualRiskGuard': {'enabled': true},
        },
      );
      expect(
        SetEaConfigPayload.manualRiskGuard(riskPercent: 2.5).toJson(),
        {
          'manualRiskGuard': {'riskPercent': 2.5},
        },
      );
    });

    test('sends the virtual switch on its own', () {
      expect(
        SetEaConfigPayload.manualRiskGuard(virtual: true).toJson(),
        {
          'manualRiskGuard': {'virtual': true},
        },
      );
    });

    test('an empty write is recognised as empty', () {
      expect(SetEaConfigPayload.manualRiskGuard().isEmpty, isTrue);
      expect(SetEaConfigPayload.manualRiskGuard(enabled: false).isEmpty, isFalse);
    });
  });

  group('BASKET_STATUS manualRiskGroups', () {
    Map<String, dynamic> frame({Object? groups}) => {
          'totalFloatingPnl': 0.0,
          'breakevenEnabled': false,
          'breakevenLocked': false,
          'positions': [_position(ticket: 1, sl: 2250)],
          if (groups != null) 'manualRiskGroups': groups,
          'timestamp': 1,
        };

    test('parses each group', () {
      final status = BasketStatusPayload.fromJson(frame(groups: [
        {
          'symbol': 'XAUUSD',
          'side': 'BUY',
          'volume': 0.51,
          'avgEntry': 2354.90,
          'sl': 2352.95,
          'riskMoney': 99.55,
          'budgetMoney': 100,
          'state': 'OK',
        },
        {
          'symbol': 'XAUUSD',
          'side': 'SELL',
          'volume': 0.10,
          'avgEntry': 2360.00,
          'sl': 2360.21,
          'riskMoney': 2.1,
          'budgetMoney': 100,
          'state': 'OVER_BUDGET',
          'note': 'already losing more than the budget',
        },
      ]));
      final groups = status.manualRiskGroups!;
      expect(groups, hasLength(2));
      expect(groups.first.sl, 2352.95);
      expect(groups.last.state, ManualRiskGroupState.overBudget);
      expect(status.manualRiskGroupFor('XAUUSD', OrderSide.sell)!.note, contains('budget'));
      expect(status.manualRiskGroupFor('EURUSD', OrderSide.buy), isNull);
    });

    test('absent means the guard is off (null), not "on with nothing"', () {
      expect(BasketStatusPayload.fromJson(frame()).manualRiskGroups, isNull);
      expect(BasketStatusPayload.fromJson(frame(groups: [])).manualRiskGroups, isEmpty);
    });

    test('skips a malformed entry and reads an unknown state cautiously', () {
      final status = BasketStatusPayload.fromJson(frame(groups: [
        {'symbol': 'XAUUSD'},
        {'symbol': 'EURUSD', 'side': 'BUY', 'volume': 1, 'avgEntry': 1.085, 'sl': 1.084, 'state': 'SOMETHING_NEW'},
      ]));
      expect(status.manualRiskGroups, hasLength(1));
      expect(status.manualRiskGroups!.single.state, ManualRiskGroupState.error);
    });
  });

  group('position chip', () {
    const group = ManualRiskGroupStatus(
      symbol: 'XAUUSD',
      side: OrderSide.buy,
      volume: 0.51,
      avgEntry: 2354.9,
      sl: 2352.95,
      riskMoney: 99.55,
      budgetMoney: 100,
      state: ManualRiskGroupState.ok,
    );

    BasketPosition position({double sl = 0, int magic = 0}) =>
        BasketPosition.fromJson(_position(ticket: 7, sl: sl, magic: magic));

    test('names whose stop is in force', () {
      expect(manualRiskChipLabel(position(sl: 2352.95), group), 'SL by risk guard');
      expect(manualRiskChipLabel(position(sl: 2353.50), group), 'Your SL kept (risk guard)');
      expect(manualRiskChipLabel(position(), group), 'Risk guard: setting SL');
    });

    test('nothing when the guard is not covering it', () {
      expect(manualRiskChipLabel(position(sl: 2352.95), null), isNull);
      // Another EA's position is never the guard's.
      expect(manualRiskChipLabel(position(sl: 2352.95, magic: 1234), group), isNull);
    });
  });

  group('account wipe-out chip', () {
    SymbolNetExposure exposure({required String netSide, double? wipeout = 2100.55}) => SymbolNetExposure.fromJson({
          'symbol': 'XAUUSD',
          'buyLots': netSide == 'SELL' ? 0.0 : 1.0,
          'sellLots': netSide == 'BUY' ? 0.0 : 1.0,
          'netLots': netSide == 'BUY' ? 1.0 : netSide == 'SELL' ? -1.0 : 0.0,
          'netSide': netSide,
          'currentPrice': 2350.0,
          'breakevenPrice': null,
          'lockedPnl': null,
          'killSwitchTriggerPrice': null,
          'accountWipeoutPrice': wipeout,
        });
    BasketPosition position({String direction = 'BUY'}) =>
        BasketPosition.fromJson(_position(ticket: 9, direction: direction));

    test('shows the wipe-out price on the side of the net exposure', () {
      expect(accountWipeoutChipLabel(position(), exposure(netSide: 'BUY'), digits: 2), 'Account wipe-out SL ≈ 2100.55');
      expect(
        accountWipeoutChipLabel(position(direction: 'SELL'), exposure(netSide: 'SELL', wipeout: 2600.1), digits: 2),
        'Account wipe-out SL ≈ 2600.10',
      );
    });

    test('nothing on the opposite side, when flat, or when not reported', () {
      expect(accountWipeoutChipLabel(position(direction: 'SELL'), exposure(netSide: 'BUY')), isNull);
      expect(accountWipeoutChipLabel(position(), exposure(netSide: 'FLAT')), isNull);
      expect(accountWipeoutChipLabel(position(), exposure(netSide: 'BUY', wipeout: null)), isNull);
      expect(accountWipeoutChipLabel(position(), null), isNull);
    });
  });

  group('previewManualRiskGroups', () {
    test('groups hand-opened positions by symbol and side, skipping EA and foreign trades', () {
      final positions = [
        _position(ticket: 1, volume: 0.01, openPrice: 2350),
        _position(ticket: 2, volume: 0.50, openPrice: 2355),
        _position(ticket: 3, direction: 'SELL', volume: 0.10, openPrice: 2360),
        _position(ticket: 4, magic: 900010, isManaged: true),
        _position(ticket: 5, magic: 4242),
      ].map(BasketPosition.fromJson).toList();

      final views = previewManualRiskGroups(
        positions: positions,
        riskPercent: 1,
        balance: 10000,
        symbolInfoFor: (_) => (tickValue: 1.0, tickSize: 0.01),
      );
      expect(views, hasLength(2));
      final buys = views.firstWhere((v) => v.side == OrderSide.buy);
      expect(buys.volume, closeTo(0.51, 1e-12));
      expect(buys.stopLoss, 2352.95);
      expect(views.firstWhere((v) => v.side == OrderSide.sell).stopLoss, 2370.00);
    });

    test('leaves the stop to the EA when the symbol has no tick data yet', () {
      final views = previewManualRiskGroups(
        positions: [BasketPosition.fromJson(_position(ticket: 1))],
        riskPercent: 1,
        balance: 10000,
        symbolInfoFor: (_) => null,
      );
      expect(views.single.stopLoss, isNull);
    });
  });
}
