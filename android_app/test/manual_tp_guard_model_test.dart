import 'package:android_app/core/models/basket_status.dart';
import 'package:android_app/core/models/ea_config.dart';
import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/core/models/set_ea_config.dart';
import 'package:android_app/features/positions/widgets/unmanaged_position_card.dart';
import 'package:android_app/features/settings/widgets/manual_tp_guard_section.dart';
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

Map<String, dynamic> _eaConfig({Map<String, dynamic>? manualTpGuard}) => {
      'rescue': {'effective': _rescueValues(), 'seed': _rescueValues(), 'settable': <String>[], 'bounds': {}},
      if (manualTpGuard != null) 'manualTpGuard': manualTpGuard,
      'activeRescues': 0,
      'persisted': true,
      'timestamp': 1,
    };

Map<String, dynamic> _position({
  required int ticket,
  String symbol = 'XAUUSD',
  String direction = 'BUY',
  double volume = 0.10,
  double openPrice = 2350,
  double tp = 0,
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
      'sl': 0,
      'tp': tp,
      'openPrice': openPrice,
      'currentPrice': openPrice,
      'isManaged': isManaged,
      'magic': magic,
    };

void main() {
  group('EA_CONFIG manualTpGuard', () {
    test('parses effective/seed/settable/bounds', () {
      final config = EaConfigPayload.fromJson(_eaConfig(manualTpGuard: {
        'effective': {'enabled': true, 'mode': 'MONEY', 'pips': 20, 'money': 35.5},
        'seed': {'enabled': false, 'mode': 'PIPS', 'pips': 20, 'money': 10},
        'settable': ['enabled', 'mode', 'pips', 'money'],
        'bounds': {
          'pips': {'min': 0.1, 'max': 10000},
          'money': {'min': 0.01, 'max': 1000000},
        },
      }))!;
      final effective = config.manualTpGuardEffective!;
      expect(effective.enabled, isTrue);
      expect(effective.mode, ManualTpMode.money);
      expect(effective.activeValue, 35.5);
      expect(config.manualTpGuardSeed!.mode, ManualTpMode.pips);
      expect(config.manualTpGuardSeed!.activeValue, 20);
      expect(config.isManualTpGuardSettable('mode'), isTrue);
      expect(config.manualTpGuardBounds['money']!.max, 1000000);
    });

    test('an EA build without the group reads as "not reported", not "off"', () {
      final config = EaConfigPayload.fromJson(_eaConfig())!;
      expect(config.manualTpGuardEffective, isNull);
      expect(config.manualTpGuardSettable, isEmpty);
    });

    test('reads the per-guard virtual switch, absent as off', () {
      final values = {'enabled': true, 'mode': 'PIPS', 'pips': 20, 'money': 10};
      expect(EaManualTpGuardConfigValues.fromJson({...values, 'virtual': true})!.virtual, isTrue);
      expect(EaManualTpGuardConfigValues.fromJson({...values, 'virtual': false})!.virtual, isFalse);
      // An EA build older than the switch: still parsed, read as off.
      expect(EaManualTpGuardConfigValues.fromJson(values)!.virtual, isFalse);
    });

    test('a half-reported group or an unknown mode is not trusted', () {
      expect(EaManualTpGuardConfigValues.fromJson({'enabled': true, 'mode': 'PIPS'}), isNull);
      expect(
        EaManualTpGuardConfigValues.fromJson({'enabled': true, 'mode': 'PERCENT', 'pips': 20, 'money': 10}),
        isNull,
      );
    });
  });

  group('SET_EA_CONFIG manualTpGuard payload', () {
    test('sends only what changed, mode on its wire name', () {
      expect(
        SetEaConfigPayload.manualTpGuard(requestId: 'mtg-1', enabled: true).toJson(),
        {
          'requestId': 'mtg-1',
          'manualTpGuard': {'enabled': true},
        },
      );
      expect(
        SetEaConfigPayload.manualTpGuard(mode: ManualTpMode.money, money: 25).toJson(),
        {
          'manualTpGuard': {'mode': 'MONEY', 'money': 25.0},
        },
      );
      expect(
        SetEaConfigPayload.manualTpGuard(pips: 15).toJson(),
        {
          'manualTpGuard': {'pips': 15.0},
        },
      );
    });

    test('sends the virtual switch on its own', () {
      expect(
        SetEaConfigPayload.manualTpGuard(virtual: true).toJson(),
        {
          'manualTpGuard': {'virtual': true},
        },
      );
      expect(SetEaConfigPayload.manualTpGuard(virtual: false).isEmpty, isFalse);
    });

    test('an empty write is recognised as empty', () {
      expect(SetEaConfigPayload.manualTpGuard().isEmpty, isTrue);
      expect(SetEaConfigPayload.manualTpGuard(enabled: false).isEmpty, isFalse);
    });
  });

  group('BASKET_STATUS manualTpGroups', () {
    Map<String, dynamic> frame({Object? groups}) => {
          'totalFloatingPnl': 0.0,
          'breakevenEnabled': false,
          'breakevenLocked': false,
          'positions': [_position(ticket: 1, tp: 2352)],
          if (groups != null) 'manualTpGroups': groups,
          'timestamp': 1,
        };

    test('parses each group', () {
      final status = BasketStatusPayload.fromJson(frame(groups: [
        {
          'symbol': 'XAUUSD',
          'side': 'BUY',
          'volume': 0.20,
          'avgEntry': 2345.0,
          'tp': 2346.0,
          'targetMoney': 20.0,
          'traderTpCount': 1,
          'state': 'OK',
        },
        {
          'symbol': 'XAUUSD',
          'side': 'SELL',
          'volume': 0.10,
          'avgEntry': 2360.0,
          'tp': 2358.0,
          'targetMoney': 20.0,
          'traderTpCount': 0,
          'state': 'BEYOND_PRICE',
          'note': 'price is already past the target',
        },
      ]));
      final groups = status.manualTpGroups!;
      expect(groups, hasLength(2));
      expect(groups.first.tp, 2346.0);
      expect(groups.first.traderTpCount, 1);
      expect(groups.last.state, ManualTpGroupState.beyondPrice);
      expect(status.manualTpGroupFor('XAUUSD', OrderSide.sell)!.note, contains('past'));
      expect(status.manualTpGroupFor('EURUSD', OrderSide.buy), isNull);
    });

    test('absent means the guard is off (null), not "on with nothing"', () {
      expect(BasketStatusPayload.fromJson(frame()).manualTpGroups, isNull);
      expect(BasketStatusPayload.fromJson(frame(groups: [])).manualTpGroups, isEmpty);
    });

    test('skips a malformed entry and reads an unknown state cautiously', () {
      final status = BasketStatusPayload.fromJson(frame(groups: [
        {'symbol': 'XAUUSD'},
        {'symbol': 'EURUSD', 'side': 'BUY', 'volume': 1, 'avgEntry': 1.085, 'tp': 1.087, 'state': 'SOMETHING_NEW'},
      ]));
      expect(status.manualTpGroups, hasLength(1));
      expect(status.manualTpGroups!.single.state, ManualTpGroupState.error);
      expect(status.manualTpGroups!.single.traderTpCount, 0);
    });
  });

  group('position chip', () {
    ManualTpGroupStatus group({ManualTpGroupState state = ManualTpGroupState.ok}) => ManualTpGroupStatus(
          symbol: 'XAUUSD',
          side: OrderSide.buy,
          volume: 0.2,
          avgEntry: 2345,
          tp: 2346,
          targetMoney: 20,
          traderTpCount: 0,
          state: state,
        );

    BasketPosition position({double tp = 0, int magic = 0}) =>
        BasketPosition.fromJson(_position(ticket: 7, tp: tp, magic: magic));

    test('names whose TP is in force', () {
      expect(manualTpChipLabel(position(tp: 2346), group()), 'TP by TP guard');
      expect(manualTpChipLabel(position(tp: 2400), group()), 'Your TP kept (TP guard)');
      expect(manualTpChipLabel(position(), group()), 'TP guard: setting TP');
      expect(manualTpChipLabel(position(), group(state: ManualTpGroupState.beyondPrice)), 'TP guard: past target');
    });

    test('nothing when the guard is not covering it', () {
      expect(manualTpChipLabel(position(tp: 2346), null), isNull);
      expect(manualTpChipLabel(position(tp: 2346, magic: 1234), group()), isNull);
    });
  });

  group('previewManualTpGroups', () {
    test('groups hand-opened positions, counts trader TPs, skips EA and foreign trades', () {
      final positions = [
        _position(ticket: 1, volume: 0.10, openPrice: 2350),
        _position(ticket: 2, volume: 0.10, openPrice: 2340, tp: 2400),
        _position(ticket: 3, direction: 'SELL', volume: 0.10, openPrice: 2360),
        _position(ticket: 4, magic: 900010, isManaged: true),
        _position(ticket: 5, magic: 4242),
      ].map(BasketPosition.fromJson).toList();

      final views = previewManualTpGroups(
        positions: positions,
        mode: ManualTpMode.money,
        value: 20,
        symbolInfoFor: (_) => (tickValue: 1.0, tickSize: 0.01, pipSize: 0.01),
      );
      expect(views, hasLength(2));
      final buy = views.firstWhere((v) => v.side == OrderSide.buy);
      expect(buy.volume, closeTo(0.20, 1e-9));
      expect(buy.takeProfit, 2346.00);
      expect(buy.traderTpCount, 1);
      final sell = views.firstWhere((v) => v.side == OrderSide.sell);
      expect(sell.takeProfit, 2358.00);
    });

    test('no symbol info: the group is still listed, without a TP', () {
      final views = previewManualTpGroups(
        positions: [BasketPosition.fromJson(_position(ticket: 1))],
        mode: ManualTpMode.pips,
        value: 20,
        symbolInfoFor: (_) => null,
      );
      expect(views.single.takeProfit, isNull);
    });
  });
}
