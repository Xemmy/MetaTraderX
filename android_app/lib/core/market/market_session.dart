/// The four forex trading sessions, as data.
///
/// Deliberately data and nothing else -- every derived answer (when a
/// session opens in *your* timezone, whether it is open now, when the
/// London/New York overlap runs) lives in `session_clock.dart`, so the
/// arithmetic can be unit-tested against a fixed clock without a widget or
/// a device timezone in sight.
///
/// **Why an IANA zone id and not a UTC offset.** A session's hours are
/// defined in its own market's local time, and three of these four markets
/// observe daylight saving on *different* dates -- the US springs forward
/// roughly three weeks before the EU, and Sydney is on the southern
/// hemisphere's opposite schedule. A stored offset would be right for part
/// of the year and silently an hour wrong for the rest. The zone id lets
/// `package:timezone` resolve the correct offset for whatever instant is
/// being asked about.
library;

/// One session's fixed, market-local definition.
class MarketSession {
  const MarketSession({
    required this.id,
    required this.name,
    required this.zoneId,
    required this.openHour,
    required this.openMinute,
    required this.closeHour,
    required this.closeMinute,
  });

  /// Stable key for SharedPreferences and notification-id derivation.
  /// Never shown to the trader -- [name] is.
  final String id;

  final String name;

  /// IANA zone id, e.g. `Europe/London`. Resolved through
  /// `tz.getLocation` so DST is applied per-instant.
  final String zoneId;

  final int openHour;
  final int openMinute;
  final int closeHour;
  final int closeMinute;

  /// True when the session's close falls on the market-local *next* day
  /// (none of the four do today, but the arithmetic in session_clock.dart
  /// handles it so a future 24h/overnight session doesn't need a rewrite).
  bool get closesNextDay =>
      closeHour < openHour || (closeHour == openHour && closeMinute <= openMinute);
}

/// The four sessions, ordered as they open on a normal weekday.
///
/// These hours are the widely-used retail convention, not an
/// exchange-published fact -- brokers and data vendors differ by an hour
/// here and there. They are stated in one place precisely so a trader whose
/// broker uses a different convention can change one number.
///
/// Sanity check on the convention: at these hours the windows render as
/// 01:00-10:00 / 03:00-12:00 / 11:00-20:00 / 16:00-01:00 in GMT+4 during
/// northern summer, and 00:00-09:00 / 03:00-12:00 / 12:00-21:00 /
/// 17:00-02:00 in northern winter. `test/session_clock_test.dart` pins both.
const List<MarketSession> kMarketSessions = [
  MarketSession(
    id: 'sydney',
    name: 'Sydney',
    zoneId: 'Australia/Sydney',
    openHour: 7,
    openMinute: 0,
    closeHour: 16,
    closeMinute: 0,
  ),
  MarketSession(
    id: 'tokyo',
    name: 'Tokyo',
    zoneId: 'Asia/Tokyo',
    openHour: 8,
    openMinute: 0,
    closeHour: 17,
    closeMinute: 0,
  ),
  MarketSession(
    id: 'london',
    name: 'London',
    zoneId: 'Europe/London',
    openHour: 8,
    openMinute: 0,
    closeHour: 17,
    closeMinute: 0,
  ),
  MarketSession(
    id: 'newYork',
    name: 'New York',
    zoneId: 'America/New_York',
    openHour: 8,
    openMinute: 0,
    closeHour: 17,
    closeMinute: 0,
  ),
];

MarketSession sessionById(String id) =>
    kMarketSessions.firstWhere((s) => s.id == id);

/// The two sessions whose overlap the screen highlights. Kept as ids rather
/// than indices so reordering [kMarketSessions] can't silently repoint it.
const String kOverlapFirstSessionId = 'london';
const String kOverlapSecondSessionId = 'newYork';

/// The forex week, defined in New York time because that is how the
/// interbank week is conventionally bounded -- Sunday 17:00 to Friday 17:00
/// ET. Expressed in a DST-observing zone on purpose: in GMT+4 this is
/// Mon 02:00-Sat 02:00 in winter but Mon 01:00-Sat 01:00 in summer.
const String kForexWeekZoneId = 'America/New_York';
const int kForexWeekOpenWeekday = DateTime.sunday;
const int kForexWeekOpenHour = 17;
const int kForexWeekCloseWeekday = DateTime.friday;
const int kForexWeekCloseHour = 17;
