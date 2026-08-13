import 'package:android_app/core/models/account_snapshot.dart';
import 'package:android_app/core/models/emergency_halt.dart';
import 'package:android_app/core/models/mtf_structure.dart';
import 'package:flutter_test/flutter_test.dart';

import 'mtf_structure_test.dart' show broadcast;

void main() {
  // Formerly `marginLevelEstimate`, which is what the Dashboard labelled it.
  // It never computed MT5's margin level (equity / margin-in-use) -- no
  // broadcast carries a margin-used field -- so it is now named for the ratio
  // it actually returns. Behaviour is unchanged; only the name is.
  group('equityToBalancePercent', () {
    test('equity == balance -> 100%, i.e. nothing floating', () {
      const snapshot = AccountSnapshot(balance: 1000, equity: 1000);
      expect(snapshot.equityToBalancePercent, closeTo(100, 1e-9));
    });

    test('equity above balance -> above 100%', () {
      const snapshot = AccountSnapshot(balance: 1000, equity: 1250);
      expect(snapshot.equityToBalancePercent, closeTo(125, 1e-9));
    });

    test('equity below balance -> below 100%, i.e. open positions underwater', () {
      const snapshot = AccountSnapshot(balance: 1000, equity: 900);
      expect(snapshot.equityToBalancePercent, closeTo(90, 1e-9));
    });

    test('null when balance or equity is missing', () {
      expect(const AccountSnapshot(equity: 1000).equityToBalancePercent, isNull);
      expect(const AccountSnapshot(balance: 1000).equityToBalancePercent, isNull);
    });

    test('null when balance is zero or negative', () {
      expect(const AccountSnapshot(balance: 0, equity: 100).equityToBalancePercent, isNull);
      expect(const AccountSnapshot(balance: -50, equity: 100).equityToBalancePercent, isNull);
    });
  });

  group('copyWith emergencyHalt (Safety Lockout)', () {
    const halt = EmergencyHaltStatus(
      reason: 'MAX_DRAWDOWN',
      equity: 8500,
      peakEquity: 10000,
      drawdownPercent: 15.3,
      maxDrawdownPercent: 15.0,
      timestamp: 1700000000000,
    );

    test('survives an unrelated copyWith', () {
      const snapshot = AccountSnapshot(emergencyHalt: halt);
      expect(snapshot.copyWith(equity: 9000).emergencyHalt, same(halt));
    });

    test('an explicit null clears it', () {
      // The whole point of the _unset sentinel: SAFETY_LOCKOUT_CLEARED has
      // to be able to clear the lockout. Under the previous `?? this.x`
      // copyWith this was impossible and the banner was stuck for the
      // lifetime of the app session.
      const snapshot = AccountSnapshot(emergencyHalt: halt);
      expect(snapshot.copyWith(emergencyHalt: null).emergencyHalt, isNull);
    });

    test('can be set from clear', () {
      expect(const AccountSnapshot().copyWith(emergencyHalt: halt).emergencyHalt, same(halt));
    });
  });

  group('copyWith structure fields (Multi-Timeframe Structure & POI Engine)', () {
    final map = MtfStructureMap.fromJson(broadcast());
    final snapshot = MtfStructureSnapshot.fromJson({
      ...broadcast(),
      'available': true,
      'message': 'D1 is compressing.',
      'asOfMs': DateTime.now().millisecondsSinceEpoch,
      'ageMs': 0,
      'stale': false,
    });

    test('round-trips both fields', () {
      final updated = const AccountSnapshot().copyWith(mtfStructure: map, structureSnapshot: snapshot);
      expect(updated.mtfStructure, same(map));
      expect(updated.structureSnapshot, same(snapshot));
    });

    test('survives an unrelated copyWith', () {
      final base = const AccountSnapshot().copyWith(mtfStructure: map, structureSnapshot: snapshot);
      final updated = base.copyWith(equity: 9000);
      expect(updated.mtfStructure, same(map));
      expect(updated.structureSnapshot, same(snapshot));
    });

    test('a new broadcast replaces the map without touching the pull-based snapshot', () {
      final base = const AccountSnapshot().copyWith(mtfStructure: map, structureSnapshot: snapshot);
      final next = MtfStructureMap.fromJson(broadcast(overrides: {'macroBias': 'EXPANSION'}));
      final updated = base.copyWith(mtfStructure: next);

      expect(updated.mtfStructure!.macroBias, StructureMacroBias.expansion);
      expect(updated.structureSnapshot, same(snapshot));
    });
  });
}
