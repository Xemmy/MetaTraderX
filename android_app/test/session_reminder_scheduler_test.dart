import 'package:android_app/core/market/market_session.dart';
import 'package:android_app/core/market/session_clock.dart';
import 'package:android_app/core/notifications/session_reminder_scheduler.dart';
import 'package:android_app/core/settings/session_prefs_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/data/latest.dart' as tzdata;

class _ScheduledCall {
  _ScheduledCall(this.id, this.title, this.body, this.whenUtc, this.exact);

  final int id;
  final String title;
  final String body;
  final DateTime whenUtc;
  final bool exact;
}

class _FakeSink implements SessionNotificationSink {
  final List<_ScheduledCall> scheduled = [];
  final List<int> cancelled = [];

  @override
  Future<void> schedule({
    required int id,
    required String title,
    required String body,
    required DateTime whenUtc,
    required bool exact,
  }) async {
    scheduled.add(_ScheduledCall(id, title, body, whenUtc, exact));
  }

  @override
  Future<void> cancel(int id) async => cancelled.add(id);
}

void main() {
  setUpAll(tzdata.initializeTimeZones);

  late _FakeSink sink;
  late SessionReminderScheduler scheduler;

  setUp(() {
    sink = _FakeSink();
    scheduler = SessionReminderScheduler(sink);
  });

  Map<String, SessionReminderPref> prefsWith({
    required Set<String> enabled,
    SessionLeadTime lead = SessionLeadTime.fiveMinutes,
  }) {
    return {
      for (final session in kMarketSessions)
        session.id: SessionReminderPref(
          enabled: enabled.contains(session.id),
          lead: lead,
        ),
    };
  }

  // Thursday, mid-week, mid-morning UAE.
  final now = DateTime.parse('2026-01-15T08:00:00Z');

  test('schedules nothing for a session whose reminder is off', () async {
    await scheduler.reschedule(prefs: prefsWith(enabled: {}), nowUtc: now, exact: true);
    expect(sink.scheduled, isEmpty);
  });

  test('arms the horizon for an enabled session only', () async {
    await scheduler.reschedule(
      prefs: prefsWith(enabled: {'london'}),
      nowUtc: now,
      exact: true,
    );
    expect(sink.scheduled, isNotEmpty);
    expect(sink.scheduled.every((c) => c.title == 'London session'), isTrue);
  });

  test('never schedules an open that falls outside the forex week', () async {
    await scheduler.reschedule(
      prefs: prefsWith(enabled: {'london', 'sydney', 'tokyo', 'newYork'}),
      nowUtc: now,
      exact: true,
    );
    expect(sink.scheduled, isNotEmpty);
    for (final call in sink.scheduled) {
      // Every reminder is a lead time ahead of a real open, so the open it
      // points at must itself be inside the tradeable week.
      final open = call.whenUtc.add(const Duration(minutes: 5));
      expect(
        isForexOpenAt(open),
        isTrue,
        reason: 'reminder at ${call.whenUtc} points at a closed-market open',
      );
    }
  });

  test('ids stay inside each session block and never collide', () async {
    await scheduler.reschedule(
      prefs: prefsWith(enabled: {'sydney', 'tokyo', 'london', 'newYork'}),
      nowUtc: now,
      exact: true,
    );
    final ids = sink.scheduled.map((c) => c.id).toList();
    expect(ids.toSet().length, ids.length, reason: 'duplicate notification id');

    for (final call in sink.scheduled) {
      final offset = call.id - kSessionNotificationIdBase;
      final sessionIndex = offset ~/ kSessionNotificationIdStride;
      expect(sessionIndex, inInclusiveRange(0, kMarketSessions.length - 1));
      final expectedTitle = '${kMarketSessions[sessionIndex].name} session';
      expect(call.title, expectedTitle, reason: 'id ${call.id} landed in the wrong block');
    }
  });

  // The price-alert path derives ids from `rule.id.hashCode` in the same
  // plugin-wide namespace, so the session block has to be somewhere a
  // hash is unlikely to land -- and, more importantly, cancelling the
  // session block must never walk outside it.
  test('cancels only its own id block', () async {
    await scheduler.cancelAll();
    expect(sink.cancelled, isNotEmpty);
    for (final id in sink.cancelled) {
      expect(id, greaterThanOrEqualTo(kSessionNotificationIdBase));
      expect(
        id,
        lessThan(
          kSessionNotificationIdBase +
              kMarketSessions.length * kSessionNotificationIdStride,
        ),
      );
    }
  });

  test('turning a session off cancels its slots and reschedules nothing for it', () async {
    await scheduler.reschedule(
      prefs: prefsWith(enabled: {'london'}),
      nowUtc: now,
      exact: true,
    );
    final londonIndex = kMarketSessions.indexWhere((s) => s.id == 'london');
    expect(
      sink.scheduled.map((c) => c.id),
      contains(sessionNotificationId(londonIndex, 0)),
    );

    sink.scheduled.clear();
    sink.cancelled.clear();
    await scheduler.reschedule(prefs: prefsWith(enabled: {}), nowUtc: now, exact: true);

    expect(sink.scheduled, isEmpty);
    expect(sink.cancelled, contains(sessionNotificationId(londonIndex, 0)));
  });

  test('lead time shifts the reminder ahead of the open', () async {
    await scheduler.reschedule(
      prefs: prefsWith(enabled: {'london'}, lead: SessionLeadTime.thirtyMinutes),
      nowUtc: now,
      exact: true,
    );
    final first = sink.scheduled.first;
    final firstOpen = upcomingOpensUtc(sessionById('london'), now, days: kReminderHorizonDays).first;
    expect(first.whenUtc, firstOpen.subtract(const Duration(minutes: 30)));
    expect(first.body, contains('30 minutes'));
  });

  test('at-open lead schedules exactly on the open and words it as now', () async {
    await scheduler.reschedule(
      prefs: prefsWith(enabled: {'london'}, lead: SessionLeadTime.atOpen),
      nowUtc: now,
      exact: true,
    );
    final firstOpen = upcomingOpensUtc(sessionById('london'), now, days: kReminderHorizonDays).first;
    expect(sink.scheduled.first.whenUtc, firstOpen);
    expect(sink.scheduled.first.body, contains('opening now'));
  });

  test('never schedules into the past', () async {
    // Two minutes before London opens, with a 30-minute lead: that
    // reminder time has already gone by and must be skipped rather than
    // fired immediately.
    final justBeforeOpen = DateTime.parse('2026-01-15T07:58:00Z');
    await scheduler.reschedule(
      prefs: prefsWith(enabled: {'london'}, lead: SessionLeadTime.thirtyMinutes),
      nowUtc: justBeforeOpen,
      exact: true,
    );
    for (final call in sink.scheduled) {
      expect(call.whenUtc.isAfter(justBeforeOpen), isTrue);
    }
  });

  test('passes the exact/inexact decision through to the sink', () async {
    await scheduler.reschedule(
      prefs: prefsWith(enabled: {'london'}),
      nowUtc: now,
      exact: false,
    );
    expect(sink.scheduled.every((c) => !c.exact), isTrue);
  });
}
