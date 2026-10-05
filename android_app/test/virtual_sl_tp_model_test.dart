import 'package:android_app/core/models/basket_status.dart';
import 'package:android_app/core/models/ea_config.dart';
import 'package:android_app/core/models/set_ea_config.dart';
import 'package:android_app/features/positions/widgets/unmanaged_position_card.dart';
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

Map<String, dynamic> _eaConfig({Map<String, dynamic>? virtualSlTp}) => {
      'rescue': {'effective': _rescueValues(), 'seed': _rescueValues(), 'settable': <String>[], 'bounds': {}},
      if (virtualSlTp != null) 'virtualSlTp': virtualSlTp,
      'activeRescues': 0,
      'persisted': true,
      'timestamp': 1,
    };

Map<String, dynamic> _position({Map<String, dynamic> extra = const {}}) => {
      'ticket': 1,
      'orderId': '',
      'tranche': 'Manual',
      'symbol': 'XAUUSD',
      'direction': 'BUY',
      'volume': 0.10,
      'floatingPnl': 0.0,
      'swap': 0.0,
      'commission': 0.0,
      'sl': 2340.0,
      'tp': 2360.0,
      'openPrice': 2350.0,
      'currentPrice': 2351.0,
      'isManaged': false,
      'magic': 0,
      ...extra,
    };

void main() {
  group('EA_CONFIG virtualSlTp', () {
    test('parses effective/seed/settable', () {
      final config = EaConfigPayload.fromJson(_eaConfig(virtualSlTp: {
        'effective': {'enabled': true},
        'seed': {'enabled': false},
        'settable': ['enabled'],
        'bounds': <String, dynamic>{},
      }))!;
      expect(config.virtualSlTpEffective!.enabled, isTrue);
      expect(config.virtualSlTpSeed!.enabled, isFalse);
      expect(config.isVirtualSlTpSettable('enabled'), isTrue);
    });

    test('an EA build without the group reads as "not reported", not "off"', () {
      final config = EaConfigPayload.fromJson(_eaConfig())!;
      expect(config.virtualSlTpEffective, isNull);
      expect(config.virtualSlTpSeed, isNull);
      expect(config.virtualSlTpSettable, isEmpty);
      expect(config.isVirtualSlTpSettable('enabled'), isFalse);
    });

    test('a non-boolean switch is "not reported", never a guessed false', () {
      final config = EaConfigPayload.fromJson(_eaConfig(virtualSlTp: {
        'effective': {'enabled': 'yes'},
        'seed': {},
        'settable': ['enabled'],
      }))!;
      expect(config.virtualSlTpEffective, isNull);
      expect(config.virtualSlTpSeed, isNull);
    });
  });

  group('SET_EA_CONFIG virtualSlTp payload', () {
    test('builds a group-only payload', () {
      final payload = SetEaConfigPayload.virtualSlTp(requestId: 'vsl-1', enabled: true);
      expect(payload.isEmpty, isFalse);
      expect(payload.toJson(), {
        'requestId': 'vsl-1',
        'virtualSlTp': {'enabled': true},
      });
    });

    test('false is a real change, not an empty payload', () {
      final payload = SetEaConfigPayload.virtualSlTp(enabled: false);
      expect(payload.isEmpty, isFalse);
      expect(payload.toJson(), {
        'virtualSlTp': {'enabled': false},
      });
    });

    test('a payload without it carries no virtualSlTp key', () {
      final payload = SetEaConfigPayload.manualTpGuard(enabled: true);
      expect(payload.toJson().containsKey('virtualSlTp'), isFalse);
    });
  });

  group('BASKET_STATUS position virtual flags', () {
    test('absent flags (older EA) read as broker-side', () {
      final p = BasketPosition.fromJson(_position());
      expect(p.slVirtual, isFalse);
      expect(p.tpVirtual, isFalse);
      expect(p.sl, 2340.0);
      expect(virtualLevelsChipLabel(p), isNull);
    });

    test('flags are read, and sl/tp stay the effective levels', () {
      final both = BasketPosition.fromJson(_position(extra: {'slVirtual': true, 'tpVirtual': true}));
      expect(both.slVirtual, isTrue);
      expect(both.tpVirtual, isTrue);
      expect(both.sl, 2340.0);
      expect(both.tp, 2360.0);
      expect(virtualLevelsChipLabel(both), 'Virtual SL + TP');
    });

    test('one virtual field names just that field', () {
      expect(virtualLevelsChipLabel(BasketPosition.fromJson(_position(extra: {'slVirtual': true}))), 'Virtual SL');
      expect(virtualLevelsChipLabel(BasketPosition.fromJson(_position(extra: {'tpVirtual': true}))), 'Virtual TP');
    });

    test('a non-true flag value is not virtual', () {
      final p = BasketPosition.fromJson(_position(extra: {'slVirtual': 'true', 'tpVirtual': 1}));
      expect(p.slVirtual, isFalse);
      expect(p.tpVirtual, isFalse);
    });
  });
}
