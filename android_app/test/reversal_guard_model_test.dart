import 'package:android_app/core/models/basket_status.dart';
import 'package:android_app/core/models/ea_config.dart';
import 'package:android_app/core/models/execute_order.dart';
import 'package:android_app/core/models/set_ea_config.dart';
import 'package:android_app/features/settings/widgets/reversal_guard_section.dart';
import 'package:flutter_test/flutter_test.dart';

/// Close on Reversal on the wire: EA_CONFIG's `reversalGuard` group,
/// BASKET_STATUS's `reversalGroups`, and SET_EA_CONFIG's write.
void main() {
  Map<String, dynamic> values({Object? timeframe = 'M1'}) => {
        'enabled': true,
        'armMoney': 20.0,
        'givebackPercent': 40.0,
        'lockMoney': 5.0,
        'candleSignal': true,
        if (timeframe != null) 'timeframe': timeframe,
        'minBodyPoints': 0,
      };

  group('EaReversalGuardConfigValues', () {
    test('parses a full group', () {
      final v = EaReversalGuardConfigValues.fromJson(values())!;
      expect(v.enabled, isTrue);
      expect(v.armMoney, 20);
      expect(v.givebackPercent, 40);
      expect(v.lockMoney, 5);
      expect(v.candleSignal, isTrue);
      expect(v.timeframe, ReversalTimeframe.m1);
    });

    test('a partial or unknown group reads as not reported', () {
      expect(EaReversalGuardConfigValues.fromJson(values(timeframe: null)), isNull);
      expect(EaReversalGuardConfigValues.fromJson(values(timeframe: 'H4')), isNull);
      expect(EaReversalGuardConfigValues.fromJson('nope'), isNull);
    });

    test('EaConfigPayload carries it, and an older EA leaves it null', () {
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
      Map<String, dynamic> config({bool withGroup = true}) => {
            'rescue': {'effective': rescue, 'seed': rescue, 'settable': <String>[], 'bounds': {}},
            if (withGroup)
              'reversalGuard': {
                'effective': values(),
                'seed': values(),
                'settable': ['enabled', 'armMoney'],
                'bounds': {
                  'armMoney': {'min': 0.01, 'max': 1000000},
                },
              },
            'timestamp': 0,
          };
      final withIt = EaConfigPayload.fromJson(config())!;
      expect(withIt.reversalGuardEffective?.armMoney, 20);
      expect(withIt.isReversalGuardSettable('armMoney'), isTrue);
      expect(withIt.reversalGuardBounds['armMoney']?.max, 1000000);
      final without = EaConfigPayload.fromJson(config(withGroup: false))!;
      expect(without.reversalGuardEffective, isNull);
      expect(without.reversalGuardSettable, isEmpty);
    });
  });

  group('SetEaConfigPayload.reversalGuard', () {
    test('sends only the fields given', () {
      final p = SetEaConfigPayload.reversalGuard(requestId: 'r1', givebackPercent: 30, timeframe: ReversalTimeframe.m5);
      expect(p.isEmpty, isFalse);
      expect(p.toJson(), {
        'requestId': 'r1',
        'reversalGuard': {'givebackPercent': 30.0, 'timeframe': 'M5'},
      });
    });

    test('nothing given is empty', () {
      expect(SetEaConfigPayload.reversalGuard().isEmpty, isTrue);
    });
  });

  group('BASKET_STATUS reversalGroups', () {
    Map<String, dynamic> basket({Object? groups}) => {
          'totalFloatingPnl': 0.0,
          'breakevenEnabled': false,
          'breakevenLocked': false,
          'positions': const [],
          if (groups != null) 'reversalGroups': groups,
          'timestamp': 1,
        };

    test('parses groups and finds one by symbol + side', () {
      final payload = BasketStatusPayload.fromJson(basket(groups: [
        {
          'symbol': 'XAUUSD',
          'side': 'BUY',
          'count': 3,
          'volume': 0.3,
          'netMoney': 42.1,
          'armed': true,
          'peakMoney': 60.0,
          'closeAtMoney': 36.0,
          'state': 'ARMED',
        },
        {'symbol': 'BROKEN'},
      ]));
      expect(payload.reversalGroups, hasLength(1), reason: 'a malformed entry is skipped');
      final g = payload.reversalGroupFor('XAUUSD', OrderSide.buy)!;
      expect(g.armed, isTrue);
      expect(g.state, ReversalGroupState.armed);
      expect(payload.reversalGroupFor('XAUUSD', OrderSide.sell), isNull);
      expect(reversalGroupSummary(g, 'USD'), contains('closes at ≤ \$36.00'));
    });

    test('absent means off (or an older EA), not "nothing watched"', () {
      expect(BasketStatusPayload.fromJson(basket()).reversalGroups, isNull);
    });

    test('an unknown state reads as watching, never as an imminent close', () {
      expect(ReversalGroupState.fromWire('SOMETHING_NEW'), ReversalGroupState.watching);
    });
  });
}
