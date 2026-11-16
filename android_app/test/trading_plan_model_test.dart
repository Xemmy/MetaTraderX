import 'package:android_app/core/models/trading_plan.dart';
import 'package:android_app/features/plan/screens/trading_plan_screen.dart';
import 'package:android_app/features/plan/widgets/plan_status_strip.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _state({
  Map<String, dynamic>? rules,
  Map<String, dynamic>? lock,
  Map<String, dynamic>? pending,
  int entries = 0,
  double? startBalance = 10000,
}) => {
  'accountId': '25049779',
  'plan': {
    'rules': rules ?? {'dailyLossLimitPercent': 2, 'maxEntriesPerDay': 5},
    'dayOffsetMinutes': 120,
    'commitment': true,
    'updatedAt': 1,
  },
  'pending': pending,
  'day': {'startedAt': 1000, 'endsAt': 2000, 'startBalance': startBalance, 'entries': entries, 'refusals': 1, 'breaks': 2, 'peakGainPercent': 0},
  'week': {'startedAt': 0, 'endsAt': 9000, 'startBalance': 10000},
  'lock': lock,
  'consecutiveLosses': 1,
  'asOf': 1500,
};

void main() {
  group('TradingPlanRules', () {
    test('round-trips every rule through the wire shape', () {
      const rules = TradingPlanRules(
        dailyLossLimitPercent: 2,
        weeklyLossLimitPercent: 5,
        maxEntriesPerDay: 6,
        cooldownAfterLosses: 2,
        cooldownMinutes: 30,
        tradingHours: [
          TradingWindow(days: [1, 2], start: 480, end: 1020),
        ],
        maxRiskPerOrderPercent: 1,
        profitTargetPercent: 3,
        profitGiveBackPercent: 50,
      );
      final wire = rules.toWireJson();
      expect(wire, {
        'dailyLossLimitPercent': 2.0,
        'weeklyLossLimitPercent': 5.0,
        'maxEntriesPerDay': 6,
        'cooldown': {'afterLosses': 2, 'minutes': 30},
        'tradingHours': {
          'windows': [
            {
              'days': [1, 2],
              'start': 480,
              'end': 1020,
            },
          ],
        },
        'maxRiskPerOrderPercent': 1.0,
        'dayProfitLock': {'targetPercent': 3.0, 'giveBackPercent': 50.0},
      });
      final back = TradingPlanRules.fromJson(Map<String, dynamic>.from(wire));
      expect(back.toWireJson(), wire);
    });

    test('sends only the rules that are on: the bridge rejects a null', () {
      expect(const TradingPlanRules().toWireJson(), isEmpty);
      expect(const TradingPlanRules(maxEntriesPerDay: 3).toWireJson(), {'maxEntriesPerDay': 3});
      expect(const TradingPlanRules(profitTargetPercent: 3).toWireJson(), {
        'dayProfitLock': {'targetPercent': 3.0},
      });
    });

    test('leaves out half a pause rule and empty trading hours', () {
      expect(const TradingPlanRules(cooldownAfterLosses: 2).toWireJson(), isEmpty);
      expect(const TradingPlanRules(tradingHours: []).toWireJson(), isEmpty);
      expect(const TradingPlanRules(tradingHours: []).isEmpty, isTrue);
    });
  });

  group('TradingPlanState', () {
    test('parses the bridge frame', () {
      final state = TradingPlanState.fromJson(
        _state(
          lock: {'code': 'PLAN_DAILY_LOSS', 'reason': 'Daily loss limit reached.', 'until': 2000},
          pending: {
            'rules': {'dailyLossLimitPercent': 10},
            'dayOffsetMinutes': 120,
            'commitment': true,
            'effectiveAt': 2000,
          },
          entries: 3,
        ),
      );
      expect(state.accountId, '25049779');
      expect(state.plan!.rules.dailyLossLimitPercent, 2);
      expect(state.plan!.dayOffsetMinutes, 120);
      expect(state.plan!.commitment, isTrue);
      expect(state.pending!.rules.dailyLossLimitPercent, 10);
      expect(state.pendingEffectiveAt!.millisecondsSinceEpoch, 2000);
      expect(state.dayStartBalance, 10000);
      expect(state.entries, 3);
      expect(state.refusals, 1);
      expect(state.breaks, 2);
      expect(state.lock!.code, 'PLAN_DAILY_LOSS');
      expect(state.lock!.title, 'Daily loss limit reached');
      expect(state.consecutiveLosses, 1);
      expect(state.hasRules, isTrue);
    });

    test('tolerates an account with no plan and missing parts', () {
      final state = TradingPlanState.fromJson({'accountId': 'x', 'plan': null});
      expect(state.plan, isNull);
      expect(state.hasRules, isFalse);
      expect(state.lock, isNull);
      expect(state.entries, 0);
    });

    test('a lock past its own end time is no longer a lock', () {
      final state = TradingPlanState.fromJson(_state(lock: {'code': 'PLAN_COOLDOWN', 'reason': 'Pause.', 'until': 2000}));
      DateTime at(int ms) => DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
      expect(state.lockAt(at(1999)), isNotNull);
      expect(state.lockAt(at(2000)), isNull);
    });

    test('a lock with no end time holds', () {
      final state = TradingPlanState.fromJson(_state(lock: {'code': 'PLAN_OUTSIDE_HOURS', 'reason': 'Closed.', 'until': null}));
      expect(state.lockAt(DateTime.utc(2099)), isNotNull);
    });

    test('names an unknown lock code plainly', () {
      expect(const PlanLock(code: 'PLAN_SOMETHING_NEW', reason: '').title, 'Locked by your plan');
    });
  });

  group('PlanRoom', () {
    test('is the daily limit in money minus what equity has already fallen', () {
      final room = PlanRoom.of(TradingPlanState.fromJson(_state(entries: 2)), 9858);
      expect(room.dailyLimitMoney, 200);
      expect(room.dailyRoomMoney, 58);
      expect(room.entriesMax, 5);
      expect(room.entriesLeft, 3);
    });

    test('a day in profit has the whole limit plus the gain as room', () {
      expect(PlanRoom.of(TradingPlanState.fromJson(_state()), 10100).dailyRoomMoney, 300);
    });

    test('never goes below zero', () {
      final room = PlanRoom.of(TradingPlanState.fromJson(_state(entries: 9)), 9000);
      expect(room.dailyRoomMoney, 0);
      expect(room.entriesLeft, 0);
    });

    test('has no loss figure until the day\'s starting balance and equity are known', () {
      expect(PlanRoom.of(TradingPlanState.fromJson(_state(startBalance: null)), 9900).dailyRoomMoney, isNull);
      expect(PlanRoom.of(TradingPlanState.fromJson(_state()), null).dailyRoomMoney, isNull);
    });

    test('is near the limit at a quarter of the room or on the last entry', () {
      PlanRoom room(double equity, {int entries = 0}) => PlanRoom.of(TradingPlanState.fromJson(_state(entries: entries)), equity);
      expect(room(9851).nearLimit, isFalse); // 51 of 200 left
      expect(room(9850).nearLimit, isTrue); //  50 of 200 left
      expect(room(10000, entries: 3).nearLimit, isFalse);
      expect(room(10000, entries: 4).nearLimit, isTrue);
    });

    test('is empty when no rule has a figure', () {
      final room = PlanRoom.of(TradingPlanState.fromJson(_state(rules: {'maxRiskPerOrderPercent': 1})), 10000);
      expect(room.isEmpty, isTrue);
      expect(planRoomText(room, 'USD'), isEmpty);
    });
  });

  group('labels', () {
    test('room text names the room and the entries left', () {
      final room = PlanRoom.of(TradingPlanState.fromJson(_state(entries: 2)), 9858);
      final text = planRoomText(room, 'USD');
      expect(text, contains('Room today'));
      expect(text, contains('58'));
      expect(text, contains('200'));
      expect(text, contains('3 of 5 entries left'));
    });

    test('time label is the clock today and adds the weekday otherwise', () {
      final now = DateTime(2026, 11, 16, 10, 0); // a Monday
      expect(planTimeLabel(DateTime(2026, 11, 16, 23, 5), now: now), '23:05');
      expect(planTimeLabel(DateTime(2026, 11, 17, 0, 0), now: now), 'Tue 00:00');
    });

    test('numbers accept a comma or a point', () {
      expect(parsePlanNumber('2,5'), 2.5);
      expect(parsePlanNumber(' 2.5 '), 2.5);
      expect(parsePlanNumber('abc'), isNull);
    });
  });
}
