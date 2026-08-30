/// Every time-derived answer the Market Sessions screen needs.
///
/// Pure: no Flutter, no `BuildContext`, no ambient clock. Every entry point
/// takes the instant to evaluate at, so the whole file is testable against
/// fixed dates -- which matters more here than usual, because the bugs this
/// code exists to avoid only appear on four specific days a year.
///
/// Two conventions used throughout:
/// * Every instant crossing this API is **UTC**. Callers render with
///   `.toLocal()`, which picks up the device's own zone and its DST. That
///   is why nothing here needs to know the device's IANA zone name.
/// * "Open" means the market is actually tradeable at that instant, not
///   merely that the wall clock passed the session's nominal hour. See
///   [effectiveOpenUtc].
library;

import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import 'market_session.dart';

bool _tzReady = false;

/// Resolves an IANA zone, loading the database first if nobody has yet.
///
/// `main.dart` initializes the database at startup, so in the running app
/// this is a bool check. The lazy path exists for tests and for any widget
/// pumped in isolation: `tz.getLocation` throws on an empty database, and
/// without this every existing widget test that happens to render the
/// Dashboard would start failing the moment the sessions card appeared on
/// it. Loading is idempotent and purely in-memory.
tz.Location _loc(String zoneId) {
  if (!_tzReady) {
    tzdata.initializeTimeZones();
    _tzReady = true;
  }
  return tz.getLocation(zoneId);
}

/// One session's window as absolute instants.
class SessionWindow {
  const SessionWindow({
    required this.session,
    required this.openUtc,
    required this.closeUtc,
  });

  final MarketSession session;
  final DateTime openUtc;
  final DateTime closeUtc;

  bool isOpenAt(DateTime nowUtc) =>
      !nowUtc.isBefore(openUtc) && nowUtc.isBefore(closeUtc);

  Duration get length => closeUtc.difference(openUtc);
}

/// A [start, end) instant pair with no session attached -- used for the
/// London/New York overlap and the forex week.
class InstantRange {
  const InstantRange(this.startUtc, this.endUtc);

  final DateTime startUtc;
  final DateTime endUtc;

  bool contains(DateTime nowUtc) =>
      !nowUtc.isBefore(startUtc) && nowUtc.isBefore(endUtc);

  Duration get length => endUtc.difference(startUtc);
}

/// The session's nominal window for the market-local calendar date
/// [year]/[month]/[day], as absolute instants.
///
/// `tz.TZDateTime` resolves the zone's offset for that date, so this is
/// correct across DST transitions without any offset arithmetic here.
SessionWindow nominalWindowForLocalDate(
  MarketSession session,
  int year,
  int month,
  int day,
) {
  final location = _loc(session.zoneId);
  final open = tz.TZDateTime(
    location,
    year,
    month,
    day,
    session.openHour,
    session.openMinute,
  );
  var close = tz.TZDateTime(
    location,
    year,
    month,
    day,
    session.closeHour,
    session.closeMinute,
  );
  if (!close.isAfter(open)) {
    close = tz.TZDateTime(
      location,
      year,
      month,
      day + 1,
      session.closeHour,
      session.closeMinute,
    );
  }
  return SessionWindow(
    session: session,
    openUtc: open.toUtc(),
    closeUtc: close.toUtc(),
  );
}

// --- forex week -----------------------------------------------------------

tz.TZDateTime _weekBoundaryOnOrBefore(
  DateTime instantUtc,
  int weekday,
  int hour,
) {
  final location = _loc(kForexWeekZoneId);
  var probe = tz.TZDateTime.from(instantUtc, location);
  // Walk back at most 8 days; the boundary we want is the most recent
  // occurrence of (weekday, hour) at or before `instantUtc`.
  for (var i = 0; i <= 8; i++) {
    final candidate = tz.TZDateTime(
      location,
      probe.year,
      probe.month,
      probe.day,
      hour,
    );
    if (candidate.weekday == weekday && !candidate.isAfter(probe)) {
      return candidate;
    }
    probe = tz.TZDateTime(location, probe.year, probe.month, probe.day - 1, 23, 59);
  }
  throw StateError('no week boundary found before $instantUtc');
}

/// Whether the interbank market is tradeable at [nowUtc].
///
/// Decided by which boundary is more recent: if the last Sunday-open came
/// after the last Friday-close, we are inside the week.
bool isForexOpenAt(DateTime nowUtc) {
  final lastOpen = _weekBoundaryOnOrBefore(
    nowUtc,
    kForexWeekOpenWeekday,
    kForexWeekOpenHour,
  );
  final lastClose = _weekBoundaryOnOrBefore(
    nowUtc,
    kForexWeekCloseWeekday,
    kForexWeekCloseHour,
  );
  return lastOpen.isAfter(lastClose);
}

/// The next Sunday 17:00 New York strictly after [nowUtc].
DateTime nextForexOpenUtc(DateTime nowUtc) {
  final location = _loc(kForexWeekZoneId);
  final probe = tz.TZDateTime.from(nowUtc, location);
  for (var i = 0; i <= 8; i++) {
    final candidate = tz.TZDateTime(
      location,
      probe.year,
      probe.month,
      probe.day + i,
      kForexWeekOpenHour,
    );
    if (candidate.weekday == kForexWeekOpenWeekday && candidate.isAfter(probe)) {
      return candidate.toUtc();
    }
  }
  throw StateError('no forex open found after $nowUtc');
}

/// The forex week containing or following [nowUtc], as absolute instants.
InstantRange forexWeekAround(DateTime nowUtc) {
  final open = isForexOpenAt(nowUtc)
      ? _weekBoundaryOnOrBefore(nowUtc, kForexWeekOpenWeekday, kForexWeekOpenHour).toUtc()
      : nextForexOpenUtc(nowUtc);
  final location = _loc(kForexWeekZoneId);
  final openLocal = tz.TZDateTime.from(open, location);
  for (var i = 1; i <= 8; i++) {
    final candidate = tz.TZDateTime(
      location,
      openLocal.year,
      openLocal.month,
      openLocal.day + i,
      kForexWeekCloseHour,
    );
    if (candidate.weekday == kForexWeekCloseWeekday) {
      return InstantRange(open, candidate.toUtc());
    }
  }
  throw StateError('no forex close found after $open');
}

// --- effective opens ------------------------------------------------------

/// The instant a session *actually* becomes tradeable, given the week.
///
/// Returns null when the whole nominal window falls inside the weekend, so
/// callers can simply skip it.
///
/// This is not pedantry. In northern winter Sydney's nominal Monday 07:00
/// open lands two hours *before* the interbank week reopens (Sun 17:00 New
/// York), because Sydney is on summer time while New York is on standard
/// time. Notifying at the nominal hour would page the trader at a moment
/// nothing can be traded. Clamping forward to the real reopen is the honest
/// answer, and it makes Saturday windows fall out naturally: their clamped
/// open lands past their own close, so they return null.
DateTime? effectiveOpenUtc(SessionWindow window) {
  if (isForexOpenAt(window.openUtc)) return window.openUtc;
  final reopen = nextForexOpenUtc(window.openUtc);
  if (!reopen.isBefore(window.closeUtc)) return null;
  return reopen;
}

/// The next tradeable open for [session] strictly after [nowUtc].
///
/// Scans market-local dates from yesterday forward, so a window that opened
/// before midnight device-side is still considered.
DateTime? nextOpenUtc(
  MarketSession session,
  DateTime nowUtc, {
  int searchDays = 10,
}) {
  final location = _loc(session.zoneId);
  final start = tz.TZDateTime.from(nowUtc, location);
  for (var i = -1; i < searchDays; i++) {
    final probe = tz.TZDateTime(location, start.year, start.month, start.day + i);
    final window = nominalWindowForLocalDate(
      session,
      probe.year,
      probe.month,
      probe.day,
    );
    final open = effectiveOpenUtc(window);
    if (open != null && open.isAfter(nowUtc)) return open;
  }
  return null;
}

/// Every tradeable open for [session] in the next [days] days, in order.
/// Backs the reminder scheduler's rolling horizon.
List<DateTime> upcomingOpensUtc(
  MarketSession session,
  DateTime nowUtc, {
  required int days,
}) {
  final location = _loc(session.zoneId);
  final start = tz.TZDateTime.from(nowUtc, location);
  final opens = <DateTime>[];
  for (var i = -1; i <= days; i++) {
    final probe = tz.TZDateTime(location, start.year, start.month, start.day + i);
    final window = nominalWindowForLocalDate(
      session,
      probe.year,
      probe.month,
      probe.day,
    );
    final open = effectiveOpenUtc(window);
    if (open != null && open.isAfter(nowUtc)) opens.add(open);
  }
  // Deduped, not just sorted. Two adjacent market-local dates can in
  // principle clamp to the same weekly reopen, and a duplicate here would
  // mean two notifications for one open -- or worse, two schedule calls
  // fighting over one notification id.
  final unique = opens.toSet().toList()..sort();
  return unique;
}

// --- today's windows, for the screen --------------------------------------

/// The device's UTC offset at [nowUtc].
///
/// Split out and injectable because `DateTime.toLocal()` reads the *host*
/// timezone, which would make every test here depend on the machine it runs
/// on -- CI is UTC, a developer's laptop is not. Production passes nothing
/// and gets the real device offset; tests pass `Duration(hours: 4)` for UAE.
///
/// One offset is sampled for the whole day. That is exact for the trader's
/// own zone here (Asia/Dubai has no DST) and off by an hour only on the two
/// days a year a DST-observing *device* zone transitions.
Duration deviceOffsetAt(DateTime nowUtc) => nowUtc.toLocal().timeZoneOffset;

/// The window for each session whose open falls on the **device-local**
/// calendar day containing [nowUtc].
///
/// Scans a three-day market-local span because a market-local date and a
/// device-local date can differ by up to a day in either direction -- Sydney
/// is nine hours ahead of Dubai, New York eight behind.
List<SessionWindow> windowsForLocalDay(
  DateTime nowUtc, {
  Duration? deviceOffset,
}) {
  final offset = deviceOffset ?? deviceOffsetAt(nowUtc);
  // Shift into device-local wall clock while staying on a UTC-flagged
  // DateTime, so the y/m/d comparison below is pure arithmetic with no
  // second, host-dependent timezone conversion hiding in it.
  final deviceToday = nowUtc.toUtc().add(offset);
  final windows = <SessionWindow>[];
  for (final session in kMarketSessions) {
    final location = _loc(session.zoneId);
    final anchor = tz.TZDateTime.from(nowUtc, location);
    for (var i = -1; i <= 1; i++) {
      final probe =
          tz.TZDateTime(location, anchor.year, anchor.month, anchor.day + i);
      final candidate = nominalWindowForLocalDate(
        session,
        probe.year,
        probe.month,
        probe.day,
      );
      final openLocal = candidate.openUtc.add(offset);
      if (openLocal.year == deviceToday.year &&
          openLocal.month == deviceToday.month &&
          openLocal.day == deviceToday.day) {
        windows.add(candidate);
        break;
      }
    }
  }
  return windows;
}

/// The London/New York overlap for the device-local day containing [nowUtc],
/// or null if either session has no window that day.
///
/// **Computed, never hardcoded.** The overlap is four hours for most of the
/// year, but five during the roughly three weeks in March when the US has
/// moved to DST and the EU has not, and again for the week in late October
/// when the EU falls back first.
InstantRange? overlapForLocalDay(DateTime nowUtc, {Duration? deviceOffset}) {
  final windows = windowsForLocalDay(nowUtc, deviceOffset: deviceOffset);
  SessionWindow? first;
  SessionWindow? second;
  for (final w in windows) {
    if (w.session.id == kOverlapFirstSessionId) first = w;
    if (w.session.id == kOverlapSecondSessionId) second = w;
  }
  if (first == null || second == null) return null;
  final start = first.openUtc.isAfter(second.openUtc) ? first.openUtc : second.openUtc;
  final end = first.closeUtc.isBefore(second.closeUtc) ? first.closeUtc : second.closeUtc;
  if (!end.isAfter(start)) return null;
  return InstantRange(start, end);
}
