import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:timezone/timezone.dart' as tz;

import '../market/market_session.dart';
import '../market/session_clock.dart';
import '../settings/session_prefs_repository.dart';

/// How precisely the OS agreed to deliver reminders.
///
/// Surfaced to the trader rather than kept internal: an alarm the system
/// downgraded to inexact can slip by several minutes, and a "5 min before
/// London" reminder that lands after the open is worse than one that says
/// up front it is approximate.
enum ReminderPrecision {
  /// Exact alarms granted -- delivery at the scheduled minute.
  exact,

  /// Exact-alarm permission denied or unavailable; the OS batches delivery
  /// and may slip by several minutes.
  approximate,

  /// Notification permission itself is missing, so nothing will arrive.
  blocked,
}

/// Where a scheduled reminder goes. Abstracted so the scheduling *logic*
/// -- which opens get picked, which ids they take, what gets cancelled --
/// is unit-testable without a platform channel.
abstract class SessionNotificationSink {
  Future<void> schedule({
    required int id,
    required String title,
    required String body,
    required DateTime whenUtc,
    required bool exact,
  });

  Future<void> cancel(int id);
}

/// Notification id block for session reminders.
///
/// Deliberately far away from `alert_notifier.dart`, which derives its ids
/// from `rule.id.hashCode` -- an unbounded 32-bit range that shares this
/// plugin's single id namespace. Anchoring to a high, fixed base and a
/// bounded stride keeps a session reminder from ever cancelling a price
/// alert, or vice versa.
const int kSessionNotificationIdBase = 900000;
const int kSessionNotificationIdStride = 100;

/// Days of opens armed at a time. Four sessions x 14 days is at most 56
/// pending alarms, comfortably inside Android's per-app limit, and gives
/// the horizon plenty of slack to be topped up on the next app launch.
const int kReminderHorizonDays = 14;

int sessionNotificationId(int sessionIndex, int occurrence) =>
    kSessionNotificationIdBase +
    sessionIndex * kSessionNotificationIdStride +
    occurrence;

/// Arms one local notification per upcoming session open.
///
/// **Why discrete alarms and not a daily repeat.** The obvious
/// implementation is `matchDateTimeComponents: DateTimeComponents.time`,
/// which repeats at a fixed wall-clock time. It is wrong twice over here:
/// it would fire on Saturday and Sunday when nothing is trading, and it
/// would drift by an hour every time the session's own market changes DST,
/// because the fixed time it repeats at is the *device's*, not the
/// market's. So each open is scheduled individually, and the horizon is
/// re-armed whenever the app opens or a setting changes.
class SessionReminderScheduler {
  SessionReminderScheduler(this._sink);

  final SessionNotificationSink _sink;

  /// Cancels and re-arms every session's block.
  ///
  /// Cancel-then-schedule over the whole block rather than diffing: the
  /// horizon shifts every day anyway, so a diff would save nothing and
  /// would be one more place for a stale alarm to survive a settings
  /// change.
  Future<void> reschedule({
    required Map<String, SessionReminderPref> prefs,
    required DateTime nowUtc,
    required bool exact,
  }) async {
    for (var i = 0; i < kMarketSessions.length; i++) {
      final session = kMarketSessions[i];
      for (var slot = 0; slot < kSessionNotificationIdStride; slot++) {
        await _sink.cancel(sessionNotificationId(i, slot));
      }

      final pref = prefs[session.id];
      if (pref == null || !pref.enabled) continue;

      final opens = upcomingOpensUtc(session, nowUtc, days: kReminderHorizonDays);
      var slot = 0;
      for (final open in opens) {
        final fireAt = open.subtract(Duration(minutes: pref.lead.minutes));
        // A lead time can pull the reminder back before "now" for the very
        // next open; skip rather than scheduling in the past, which the
        // platform would either drop or fire immediately.
        if (!fireAt.isAfter(nowUtc)) continue;
        if (slot >= kSessionNotificationIdStride) break;
        await _sink.schedule(
          id: sessionNotificationId(i, slot),
          title: '${session.name} session',
          body: _bodyFor(session, pref.lead),
          whenUtc: fireAt,
          exact: exact,
        );
        slot++;
      }
    }
  }

  /// Cancels every session reminder without rescheduling.
  Future<void> cancelAll() async {
    for (var i = 0; i < kMarketSessions.length; i++) {
      for (var slot = 0; slot < kSessionNotificationIdStride; slot++) {
        await _sink.cancel(sessionNotificationId(i, slot));
      }
    }
  }

  static String _bodyFor(MarketSession session, SessionLeadTime lead) =>
      lead == SessionLeadTime.atOpen
          ? '${session.name} is opening now.'
          : '${session.name} opens in ${lead.minutes} minutes.';
}

/// The real sink: flutter_local_notifications on its own channel.
class PluginSessionNotificationSink implements SessionNotificationSink {
  PluginSessionNotificationSink(this._plugin);

  final FlutterLocalNotificationsPlugin _plugin;

  /// A channel of its own, never `metatraderx_alerts`. An Android channel's
  /// user-visible name and description are fixed at creation and cannot be
  /// edited afterwards, so reusing the price-alert channel would leave
  /// session reminders permanently filed under "Price and trend alerts" in
  /// system settings -- and silencing one would silence the other.
  static const _androidDetails = AndroidNotificationDetails(
    'metatraderx_sessions',
    'Market session reminders',
    channelDescription: 'Fires when a forex trading session you follow is about to open.',
    importance: Importance.high,
    priority: Priority.high,
  );

  static const _details = NotificationDetails(
    android: _androidDetails,
    iOS: DarwinNotificationDetails(),
  );

  @override
  Future<void> schedule({
    required int id,
    required String title,
    required String body,
    required DateTime whenUtc,
    required bool exact,
  }) async {
    // Scheduled as an absolute instant in UTC. The alarm fires at that
    // moment regardless of what `tz.local` happens to be set to, which is
    // why this feature needs no device-timezone plugin -- and why a device
    // that changes timezone mid-horizon still gets the reminder at the
    // correct real-world moment.
    await _plugin.zonedSchedule(
      id,
      title,
      body,
      tz.TZDateTime.from(whenUtc.toUtc(), tz.UTC),
      _details,
      androidScheduleMode: exact
          ? AndroidScheduleMode.exactAllowWhileIdle
          : AndroidScheduleMode.inexactAllowWhileIdle,
      uiLocalNotificationDateInterpretation:
          UILocalNotificationDateInterpretation.absoluteTime,
    );
  }

  @override
  Future<void> cancel(int id) => _plugin.cancel(id);
}

/// Owns plugin initialization, permission negotiation and the scheduler.
class SessionReminderService {
  SessionReminderService([FlutterLocalNotificationsPlugin? plugin])
      : _plugin = plugin ?? FlutterLocalNotificationsPlugin() {
    _scheduler = SessionReminderScheduler(PluginSessionNotificationSink(_plugin));
  }

  final FlutterLocalNotificationsPlugin _plugin;
  late final SessionReminderScheduler _scheduler;
  bool _initialized = false;

  Future<void> _ensureInitialized() async {
    if (_initialized) return;
    const androidSettings = AndroidInitializationSettings('@mipmap/ic_launcher');
    const iosSettings = DarwinInitializationSettings();
    await _plugin.initialize(
      const InitializationSettings(android: androidSettings, iOS: iosSettings),
    );
    _initialized = true;
  }

  AndroidFlutterLocalNotificationsPlugin? get _android => _plugin
      .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

  /// Requests what the feature needs and reports what was actually granted.
  ///
  /// Called when the trader turns a reminder on -- the honest prompt point,
  /// since that is the first moment the app has a reason to ask. Note the
  /// app's existing POST_NOTIFICATIONS request only runs behind the
  /// background keep-alive path, so on a fresh install where that was never
  /// enabled this is the only thing that asks.
  Future<ReminderPrecision> requestPermissions() async {
    await _ensureInitialized();
    final android = _android;
    if (android == null) return ReminderPrecision.exact; // non-Android

    final notifications = await android.requestNotificationsPermission();
    if (notifications == false) return ReminderPrecision.blocked;

    // Exact alarms are a separate, user-revocable grant on Android 12+.
    // Denial is not fatal -- we degrade to inexact rather than silently
    // scheduling nothing.
    final exact = await android.requestExactAlarmsPermission();
    return exact == true ? ReminderPrecision.exact : ReminderPrecision.approximate;
  }

  Future<void> reschedule({
    required Map<String, SessionReminderPref> prefs,
    required ReminderPrecision precision,
    DateTime? nowUtc,
  }) async {
    await _ensureInitialized();
    if (precision == ReminderPrecision.blocked) {
      await _scheduler.cancelAll();
      return;
    }
    await _scheduler.reschedule(
      prefs: prefs,
      nowUtc: (nowUtc ?? DateTime.now()).toUtc(),
      exact: precision == ReminderPrecision.exact,
    );
  }

  Future<void> cancelAll() async {
    await _ensureInitialized();
    await _scheduler.cancelAll();
  }
}

final sessionReminderServiceProvider =
    Provider<SessionReminderService>((ref) => SessionReminderService());
