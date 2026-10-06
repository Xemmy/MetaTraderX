import 'package:android_app/core/models/basket_status.dart';
import 'package:android_app/core/models/set_global_breakeven_trail.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('BasketPosition.fromJson', () {
    test('parses all fields and identifies a Runner leg', () {
      final position = BasketPosition.fromJson({
        'ticket': 123,
        'orderId': 'abc',
        'tranche': 'C-Runner',
        'symbol': 'EURUSD',
        'floatingPnl': 12.5,
        'swap': -0.3,
        'commission': -1.0,
      });

      expect(position.ticket, 123);
      expect(position.tranche, 'C-Runner');
      expect(position.isRunner, isTrue);
    });

    test('a non-Runner leg is not identified as a Runner', () {
      final position = BasketPosition.fromJson({
        'ticket': 1,
        'orderId': 'x',
        'tranche': 'A-Scalp',
        'symbol': 'EURUSD',
        'floatingPnl': 1.0,
        'swap': 0.0,
        'commission': 0.0,
      });
      expect(position.isRunner, isFalse);
    });
  });

  group('BasketStatusPayload.fromJson', () {
    test('parses aggregate fields and the positions list', () {
      final payload = BasketStatusPayload.fromJson({
        'totalFloatingPnl': 42.0,
        'breakevenEnabled': true,
        'breakevenLocked': false,
        'positions': [
          {
            'ticket': 1,
            'orderId': 'x',
            'tranche': 'C-Runner',
            'symbol': 'EURUSD',
            'floatingPnl': 10.0,
            'swap': 0.0,
            'commission': 0.0,
          },
        ],
        'timestamp': 1700000000000,
      });

      expect(payload.totalFloatingPnl, 42.0);
      expect(payload.breakevenEnabled, isTrue);
      expect(payload.breakevenLocked, isFalse);
      expect(payload.positions, hasLength(1));
      expect(payload.positions.single.isRunner, isTrue);
    });

    test('defaults to an empty positions list when absent or malformed', () {
      final payload = BasketStatusPayload.fromJson({
        'totalFloatingPnl': 0.0,
        'breakevenEnabled': false,
        'breakevenLocked': false,
        'timestamp': 1700000000000,
      });
      expect(payload.positions, isEmpty);
    });
  });

  group('SymbolBreakevenCloseStatus.fromJson', () {
    test('parses all fields and computes distanceToTrigger', () {
      final status = SymbolBreakevenCloseStatus.fromJson({
        'symbol': 'XAUUSD',
        'flatFloor': 2.0,
        'spreadMult': 3.0,
        'pctOfPrice': 0.001,
        'net': 3.5,
        'buffer': 5.0,
      });

      expect(status.symbol, 'XAUUSD');
      expect(status.flatFloor, 2.0);
      expect(status.spreadMult, 3.0);
      expect(status.pctOfPrice, 0.001);
      expect(status.net, 3.5);
      expect(status.buffer, 5.0);
      expect(status.distanceToTrigger, closeTo(1.5, 1e-9));
    });
  });

  group('BasketStatusPayload.symbolBreakevenClose', () {
    test('parses the array from BASKET_STATUS and looks it up by symbol', () {
      final payload = BasketStatusPayload.fromJson({
        'totalFloatingPnl': 0.0,
        'breakevenEnabled': false,
        'breakevenLocked': false,
        'symbolBreakevenClose': [
          {
            'symbol': 'EURUSD',
            'flatFloor': 2.0,
            'spreadMult': 3.0,
            'pctOfPrice': 0.001,
            'net': 1.0,
            'buffer': 4.0,
          },
        ],
        'timestamp': 1700000000000,
      });

      expect(payload.symbolBreakevenClose, hasLength(1));
      expect(payload.symbolBreakevenCloseFor('EURUSD')?.buffer, 4.0);
      expect(payload.symbolBreakevenCloseFor('XAUUSD'), isNull);
    });

    test('defaults to empty when absent, for older EA builds', () {
      final payload = BasketStatusPayload.fromJson({
        'totalFloatingPnl': 0.0,
        'breakevenEnabled': false,
        'breakevenLocked': false,
        'timestamp': 1700000000000,
      });

      expect(payload.symbolBreakevenClose, isEmpty);
      expect(payload.symbolBreakevenCloseFor('EURUSD'), isNull);
    });

    test('effectiveThreshold is the buffer alone when no target was set', () {
      final payload = BasketStatusPayload.fromJson({
        'totalFloatingPnl': 0.0,
        'breakevenEnabled': false,
        'breakevenLocked': false,
        'symbolBreakevenClose': [
          {
            'symbol': 'EURUSD',
            'flatFloor': 2.0,
            'spreadMult': 3.0,
            'pctOfPrice': 0.001,
            'net': 1.0,
            'buffer': 4.0,
          },
        ],
        'timestamp': 1700000000000,
      });

      final status = payload.symbolBreakevenCloseFor('EURUSD')!;
      expect(status.targetProfitMoney, isNull);
      expect(status.effectiveThreshold, 4.0);
      expect(status.distanceToTrigger, 3.0);
    });

    test('effectiveThreshold is the target when it exceeds the buffer', () {
      final payload = BasketStatusPayload.fromJson({
        'totalFloatingPnl': 0.0,
        'breakevenEnabled': false,
        'breakevenLocked': false,
        'symbolBreakevenClose': [
          {
            'symbol': 'EURUSD',
            'flatFloor': 2.0,
            'spreadMult': 3.0,
            'pctOfPrice': 0.001,
            'targetProfitMoney': 20.0,
            'net': 1.0,
            'buffer': 4.0,
          },
        ],
        'timestamp': 1700000000000,
      });

      final status = payload.symbolBreakevenCloseFor('EURUSD')!;
      expect(status.targetProfitMoney, 20.0);
      expect(status.effectiveThreshold, 20.0);
    });

    test('effectiveThreshold stays the buffer when the target sits below it', () {
      // The buffer is a FLOOR: a target the trader set too low must never
      // lower the trigger below what the EA computed as safe.
      final payload = BasketStatusPayload.fromJson({
        'totalFloatingPnl': 0.0,
        'breakevenEnabled': false,
        'breakevenLocked': false,
        'symbolBreakevenClose': [
          {
            'symbol': 'EURUSD',
            'flatFloor': 2.0,
            'spreadMult': 3.0,
            'pctOfPrice': 0.001,
            'targetProfitMoney': 1.0,
            'net': 1.0,
            'buffer': 4.0,
          },
        ],
        'timestamp': 1700000000000,
      });

      expect(payload.symbolBreakevenCloseFor('EURUSD')!.effectiveThreshold, 4.0);
    });
  });

  group('BasketStatusPayload.symbolBreakevenLock', () {
    test('parses the array from BASKET_STATUS and looks it up by symbol', () {
      final payload = BasketStatusPayload.fromJson({
        'totalFloatingPnl': 0.0,
        'breakevenEnabled': false,
        'breakevenLocked': false,
        'symbolBreakevenLock': [
          {
            'symbol': 'EURUSD',
            'thresholdMoney': 20.0,
            'net': 5.0,
            'locked': false,
          },
        ],
        'timestamp': 1700000000000,
      });

      expect(payload.symbolBreakevenLock, hasLength(1));
      final status = payload.symbolBreakevenLockFor('EURUSD')!;
      expect(status.thresholdMoney, 20.0);
      expect(status.net, 5.0);
      expect(status.locked, isFalse);
      expect(status.distanceToTrigger, 15.0);
      expect(payload.symbolBreakevenLockFor('XAUUSD'), isNull);
    });

    test('reports locked:true once the SL-lock has fired, without vanishing', () {
      // Unlike symbolBreakevenClose (one-shot, drops off the next frame),
      // this rule stays reported after firing -- the position is still open.
      final payload = BasketStatusPayload.fromJson({
        'totalFloatingPnl': 0.0,
        'breakevenEnabled': false,
        'breakevenLocked': false,
        'symbolBreakevenLock': [
          {
            'symbol': 'EURUSD',
            'thresholdMoney': 20.0,
            'net': 22.0,
            'locked': true,
          },
        ],
        'timestamp': 1700000000000,
      });

      expect(payload.symbolBreakevenLockFor('EURUSD')?.locked, isTrue);
    });

    test('defaults to empty when absent, for older EA builds', () {
      final payload = BasketStatusPayload.fromJson({
        'totalFloatingPnl': 0.0,
        'breakevenEnabled': false,
        'breakevenLocked': false,
        'timestamp': 1700000000000,
      });

      expect(payload.symbolBreakevenLock, isEmpty);
      expect(payload.symbolBreakevenLockFor('EURUSD'), isNull);
    });
  });

  group('BasketStatusPayload.netExposure', () {
    test('parses a mixed buy/sell symbol with a breakeven price', () {
      final payload = BasketStatusPayload.fromJson({
        'totalFloatingPnl': 0.0,
        'breakevenEnabled': false,
        'breakevenLocked': false,
        'netExposure': [
          {
            'symbol': 'EURUSD',
            'buyLots': 1.0,
            'sellLots': 0.9,
            'netLots': 0.1,
            'netSide': 'BUY',
            'currentPrice': 1.1000,
            'breakevenPrice': 1.10234,
            'lockedPnl': null,
            'killSwitchTriggerPrice': 1.05,
            'accountWipeoutPrice': 0.98765,
          },
        ],
        'timestamp': 1700000000000,
      });

      final exposure = payload.netExposureFor('EURUSD')!;
      expect(exposure.buyLots, 1.0);
      expect(exposure.sellLots, 0.9);
      expect(exposure.netLots, closeTo(0.1, 1e-9));
      expect(exposure.netSide, NetExposureSide.buy);
      expect(exposure.breakevenPrice, 1.10234);
      expect(exposure.lockedPnl, isNull);
      expect(exposure.killSwitchTriggerPrice, 1.05);
      expect(exposure.accountWipeoutPrice, 0.98765);
      expect(exposure.isFullyHedged, isFalse);
      expect(payload.netExposureFor('XAUUSD'), isNull);
    });

    test('a fully-hedged symbol carries a locked P&L instead of a breakeven price', () {
      final payload = BasketStatusPayload.fromJson({
        'totalFloatingPnl': 0.0,
        'breakevenEnabled': false,
        'breakevenLocked': false,
        'netExposure': [
          {
            'symbol': 'EURUSD',
            'buyLots': 1.0,
            'sellLots': 1.0,
            'netLots': 0.0,
            'netSide': 'FLAT',
            'currentPrice': 1.1000,
            'breakevenPrice': null,
            'lockedPnl': 12.5,
            'killSwitchTriggerPrice': null,
          },
        ],
        'timestamp': 1700000000000,
      });

      final exposure = payload.netExposureFor('EURUSD')!;
      expect(exposure.isFullyHedged, isTrue);
      expect(exposure.breakevenPrice, isNull);
      expect(exposure.lockedPnl, 12.5);
      expect(exposure.killSwitchTriggerPrice, isNull);
      // Absent (EA builds before 3.70) parses as null, same as an explicit null.
      expect(exposure.accountWipeoutPrice, isNull);
    });

    test('defaults to empty when absent, for older EA builds', () {
      final payload = BasketStatusPayload.fromJson({
        'totalFloatingPnl': 0.0,
        'breakevenEnabled': false,
        'breakevenLocked': false,
        'timestamp': 1700000000000,
      });

      expect(payload.netExposure, isEmpty);
      expect(payload.netExposureFor('EURUSD'), isNull);
    });

    test('an unrecognised netSide falls back to flat', () {
      expect(NetExposureSide.fromWire('SOMETHING_NEW'), NetExposureSide.flat);
      expect(NetExposureSide.fromWire(null), NetExposureSide.flat);
    });
  });

  group('BasketStatusPayload.killSwitch', () {
    test('parses the live pre-trip drawdown snapshot', () {
      final payload = BasketStatusPayload.fromJson({
        'totalFloatingPnl': 0.0,
        'breakevenEnabled': false,
        'breakevenLocked': false,
        'killSwitch': {
          'enabled': true,
          'equity': 9500.0,
          'peakEquity': 10000.0,
          'equityFloor': 8000.0,
          'drawdownPercent': 5.0,
          'maxDrawdownPercent': 20.0,
        },
        'timestamp': 1700000000000,
      });

      final killSwitch = payload.killSwitch!;
      expect(killSwitch.enabled, isTrue);
      expect(killSwitch.equity, 9500.0);
      expect(killSwitch.peakEquity, 10000.0);
      expect(killSwitch.equityFloor, 8000.0);
      expect(killSwitch.drawdownPercent, 5.0);
      expect(killSwitch.maxDrawdownPercent, 20.0);
    });

    test('usedFraction and headroomPercent follow the ceiling', () {
      const ks = KillSwitchLiveStatus(
        enabled: true,
        equity: 9600.0,
        peakEquity: 10000.0,
        equityFloor: 9600.0,
        drawdownPercent: 1.0,
        maxDrawdownPercent: 4.0,
      );
      expect(ks.isActive, isTrue);
      expect(ks.usedFraction, 0.25);
      expect(ks.headroomPercent, 3.0);
    });

    test('headroom never goes negative past the floor', () {
      const ks = KillSwitchLiveStatus(
        enabled: true,
        equity: 9500.0,
        peakEquity: 10000.0,
        equityFloor: 9600.0,
        drawdownPercent: 5.0,
        maxDrawdownPercent: 4.0,
      );
      expect(ks.usedFraction, 1.25);
      expect(ks.headroomPercent, 0.0);
    });

    test('a disabled guard reports no usage and no headroom', () {
      const ks = KillSwitchLiveStatus(
        enabled: false,
        equity: 9500.0,
        peakEquity: 10000.0,
        equityFloor: 0.0,
        drawdownPercent: 5.0,
        maxDrawdownPercent: 0.0,
      );
      expect(ks.isActive, isFalse);
      expect(ks.usedFraction, 0.0);
      expect(ks.headroomPercent, 0.0);
    });

    test('is null when absent, for older EA builds', () {
      final payload = BasketStatusPayload.fromJson({
        'totalFloatingPnl': 0.0,
        'breakevenEnabled': false,
        'breakevenLocked': false,
        'timestamp': 1700000000000,
      });

      expect(payload.killSwitch, isNull);
    });
  });

  _basketScopeTests();
}

void _basketScopeTests() {
  BasketStatusPayload payloadWith(Map<String, dynamic> extra) => BasketStatusPayload.fromJson({
        'totalFloatingPnl': 10.0,
        'breakevenEnabled': true,
        'breakevenLocked': false,
        'positions': const [],
        'timestamp': 1,
        ...extra,
      });

  BasketPosition position({required bool isManaged, required int magic, int ticket = 1}) =>
      BasketPosition.fromJson({
        'ticket': ticket,
        'orderId': isManaged ? 'abc' : '',
        'tranche': isManaged ? 'A-Scalp' : 'Manual',
        'symbol': 'EURUSD',
        'floatingPnl': 1.0,
        'swap': 0.0,
        'commission': 0.0,
        'isManaged': isManaged,
        'magic': magic,
      });

  group('BasketCommandScope', () {
    test('an EA build that omits basketScope reads as the narrowest scope', () {
      // Such a build has no scope to widen and only ever touched its own
      // positions, so eaOnly is accurate rather than a guess.
      final status = payloadWith({});
      expect(status.basketScope, BasketCommandScope.eaOnly);
      expect(status.basketScope.includesManual, isFalse);
      expect(status.basketScope.includesForeign, isFalse);
    });

    test('an unrecognised scope name falls back to the narrowest, never the widest', () {
      // A newer EA inventing a wider name must not be read as permission the
      // app cannot describe.
      expect(BasketCommandScope.fromWire('EVERYTHING'), BasketCommandScope.eaOnly);
      expect(BasketCommandScope.fromWire(null), BasketCommandScope.eaOnly);
    });

    test('parses each wire value the EA sends', () {
      expect(payloadWith({'basketScope': 'EA'}).basketScope, BasketCommandScope.eaOnly);
      expect(payloadWith({'basketScope': 'EA_MANUAL'}).basketScope, BasketCommandScope.eaAndManual);
      expect(payloadWith({'basketScope': 'ALL'}).basketScope, BasketCommandScope.all);
    });
  });

  group('BasketStatusPayload.canCommand', () {
    final managed = position(isManaged: true, magic: 900000, ticket: 1);
    final handOpened = position(isManaged: false, magic: 0, ticket: 2);
    final foreignEa = position(isManaged: false, magic: 12345, ticket: 3);

    test('at the default scope only the EA\'s own positions are commandable', () {
      // This is the reported bug, stated as a test: Panic Break-Even and
      // "Modify SL/TP for every position" skip a hand-opened trade here.
      final status = payloadWith({'basketScope': 'EA'});
      expect(status.canCommand(managed), isTrue);
      expect(status.canCommand(handOpened), isFalse);
      expect(status.canCommand(foreignEa), isFalse);
    });

    test('EA_MANUAL adds hand-opened trades but NOT another EA\'s', () {
      final status = payloadWith({'basketScope': 'EA_MANUAL'});
      expect(status.canCommand(managed), isTrue);
      expect(status.canCommand(handOpened), isTrue);
      expect(status.canCommand(foreignEa), isFalse);
    });

    test('ALL covers every position on the account', () {
      final status = payloadWith({'basketScope': 'ALL'});
      expect(status.canCommand(managed), isTrue);
      expect(status.canCommand(handOpened), isTrue);
      expect(status.canCommand(foreignEa), isTrue);
    });

    test('provenance and permission are separate -- a hand-opened trade stays unmanaged in scope', () {
      final status = BasketStatusPayload.fromJson({
        'totalFloatingPnl': 10.0,
        'breakevenEnabled': false,
        'breakevenLocked': false,
        'basketScope': 'EA_MANUAL',
        'positions': [
          {
            'ticket': 2,
            'orderId': '',
            'tranche': 'Manual',
            'symbol': 'EURUSD',
            'floatingPnl': 1.0,
            'swap': 0.0,
            'commission': 0.0,
            'isManaged': false,
            'magic': 0,
          },
        ],
        'timestamp': 1,
      });
      expect(status.unmanagedPositions, hasLength(1));
      expect(status.managedPositions, isEmpty);
      expect(status.canCommand(status.unmanagedPositions.single), isTrue);
    });
  });

  group('BasketStatusPayload floating P&L figures', () {
    test('totalFloatingPnl stays EA-owned while basketScopeFloatingPnl widens', () {
      // The two must not be conflated: the bridge's drawdown guard reads the
      // first, the breakeven/target/trail features arm on the second.
      final status = payloadWith({
        'totalFloatingPnl': 10.0,
        'basketScopeFloatingPnl': -390.0,
        'unmanagedFloatingPnl': -400.0,
        'basketScope': 'EA_MANUAL',
      });
      expect(status.totalFloatingPnl, 10.0);
      expect(status.effectiveBasketFloatingPnl, -390.0);
      expect(status.accountFloatingPnl, -390.0);
    });

    test('falls back to totalFloatingPnl when the EA does not report the scoped figure', () {
      // On such a build the two are equal anyway -- it has no scope to widen.
      final status = payloadWith({'totalFloatingPnl': 42.0});
      expect(status.effectiveBasketFloatingPnl, 42.0);
    });

    test('carries the breakeven threshold so the UI can say what it is waiting for', () {
      expect(payloadWith({'breakevenThresholdMoney': 50.0}).breakevenThresholdMoney, 50.0);
      expect(payloadWith({}).breakevenThresholdMoney, isNull);
    });
  });

  group('BasketStatusPayload.breakevenTrailCoverage', () {
    BasketStatusPayload payloadWith(Map<String, dynamic> extra) => BasketStatusPayload.fromJson({
          'totalFloatingPnl': 10.0,
          'breakevenEnabled': true,
          'breakevenLocked': false,
          'positions': const [],
          'timestamp': 1,
          ...extra,
        });

    test('parses HALF and ALL', () {
      expect(payloadWith({'breakevenTrailCoverage': 'HALF'}).breakevenTrailCoverage, BreakevenTrailCoverage.half);
      expect(payloadWith({'breakevenTrailCoverage': 'ALL'}).breakevenTrailCoverage, BreakevenTrailCoverage.all);
    });

    test('an older EA without the field, or an unknown value, reads as ALL', () {
      expect(payloadWith({}).breakevenTrailCoverage, BreakevenTrailCoverage.all);
      expect(payloadWith({'breakevenTrailCoverage': 'QUARTER'}).breakevenTrailCoverage, BreakevenTrailCoverage.all);
    });
  });
}
