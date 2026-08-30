import 'package:android_app/core/market/market_session.dart';
import 'package:android_app/core/market/session_clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:timezone/data/latest.dart' as tzdata;

/// Clock arithmetic for the Market Sessions screen.
///
/// Every expected value here was cross-checked against the IANA database
/// independently of this implementation, so a failure means the Dart is
/// wrong rather than the fixture drifting with it.
///
/// Everything is asserted in **UTC**, and the device offset is injected
/// rather than read from `DateTime.toLocal()`. That is deliberate: CI runs
/// in UTC and a developer machine does not, so an assertion on local wall
/// clock would pass in one place and fail in the other for no real reason.
void main() {
  setUpAll(tzdata.initializeTimeZones);

  /// UAE is GMT+4 all year -- Asia/Dubai observes no DST. That is what
  /// makes it a clean fixture: the *device* clock never moves, so every
  /// shift these tests see comes from the sessions themselves.
  const uae = Duration(hours: 4);

  DateTime utc(String iso) => DateTime.parse(iso);

  /// Renders an instant as UAE wall clock, for readable expectations.
  String inUae(DateTime instantUtc) {
    final t = instantUtc.toUtc().add(uae);
    return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  }

  Map<String, String> windowsAsUaeRanges(DateTime nowUtc) {
    return {
      for (final w in windowsForLocalDay(nowUtc, deviceOffset: uae))
        w.session.name: '${inUae(w.openUtc)}-${inUae(w.closeUtc)}',
    };
  }

  group('session windows in UAE time', () {
    // Northern summer. These four ranges are exactly what the reference
    // screenshot showed, which is what pins the hour convention chosen in
    // market_session.dart.
    test('northern summer (2026-06-15) matches the reference layout', () {
      expect(windowsAsUaeRanges(utc('2026-06-15T08:00:00Z')), {
        'Sydney': '01:00-10:00',
        'Tokyo': '03:00-12:00',
        'London': '11:00-20:00',
        'New York': '16:00-01:00',
      });
    });

    // The whole point of the feature: the same four sessions land on
    // different UAE hours in winter, without the device clock moving.
    test('northern winter (2026-01-15) shifts Sydney, London and New York', () {
      expect(windowsAsUaeRanges(utc('2026-01-15T08:00:00Z')), {
        'Sydney': '00:00-09:00',
        'Tokyo': '03:00-12:00',
        'London': '12:00-21:00',
        'New York': '17:00-02:00',
      });
    });

    test('Tokyo never moves -- Japan observes no daylight saving', () {
      final summer = windowsAsUaeRanges(utc('2026-06-15T08:00:00Z'))['Tokyo'];
      final winter = windowsAsUaeRanges(utc('2026-01-15T08:00:00Z'))['Tokyo'];
      expect(summer, winter);
    });

    test('exact UTC instants, not just wall clock', () {
      final windows = windowsForLocalDay(
        utc('2026-06-15T08:00:00Z'),
        deviceOffset: uae,
      );
      final london = windows.firstWhere((w) => w.session.id == 'london');
      expect(london.openUtc, utc('2026-06-15T07:00:00Z'));
      expect(london.closeUtc, utc('2026-06-15T16:00:00Z'));
    });
  });

  group('London/New York overlap is computed, not assumed', () {
    test('four hours through most of the year', () {
      final summer = overlapForLocalDay(
        utc('2026-06-15T08:00:00Z'),
        deviceOffset: uae,
      );
      expect(summer!.length, const Duration(hours: 4));
      expect(inUae(summer.startUtc), '16:00');
      expect(inUae(summer.endUtc), '20:00');

      final winter = overlapForLocalDay(
        utc('2026-01-15T08:00:00Z'),
        deviceOffset: uae,
      );
      expect(winter!.length, const Duration(hours: 4));
      expect(inUae(winter.startUtc), '17:00');
    });

    // Mid-March: the US has moved to DST, the EU has not. Hardcoding
    // "16:00-20:00" -- as the reference screenshot does -- is wrong here.
    test('five hours while US and EU DST are misaligned (2026-03-16)', () {
      final range = overlapForLocalDay(
        utc('2026-03-16T08:00:00Z'),
        deviceOffset: uae,
      );
      expect(range!.length, const Duration(hours: 5));
      expect(inUae(range.startUtc), '16:00');
      expect(inUae(range.endUtc), '21:00');
    });
  });

  group('forex week', () {
    test('boundaries follow New York DST, so they move in UAE time', () {
      final summer = forexWeekAround(utc('2026-06-15T08:00:00Z'));
      expect(summer.startUtc, utc('2026-06-14T21:00:00Z')); // Mon 01:00 UAE
      expect(summer.endUtc, utc('2026-06-19T21:00:00Z')); // Sat 01:00 UAE

      final winter = forexWeekAround(utc('2026-01-15T08:00:00Z'));
      expect(winter.startUtc, utc('2026-01-11T22:00:00Z')); // Mon 02:00 UAE
      expect(winter.endUtc, utc('2026-01-16T22:00:00Z')); // Sat 02:00 UAE
    });

    test('closed over the weekend, open mid-week', () {
      expect(isForexOpenAt(utc('2026-01-17T12:00:00Z')), isFalse); // Saturday
      expect(isForexOpenAt(utc('2026-01-15T12:00:00Z')), isTrue); // Thursday
    });

    test('reopens at Sunday 17:00 New York', () {
      expect(
        nextForexOpenUtc(utc('2026-01-17T12:00:00Z')),
        utc('2026-01-18T22:00:00Z'),
      );
    });
  });

  group('effective opens', () {
    // A session whose nominal open falls inside the weekend is not a
    // tradeable open at all.
    test('a Saturday window yields no open', () {
      final saturday = nominalWindowForLocalDate(sessionById('london'), 2026, 1, 17);
      expect(effectiveOpenUtc(saturday), isNull);
    });

    // In northern winter Sydney's nominal Monday 07:00 lands two hours
    // before the interbank week reopens, because Sydney is on summer time
    // while New York is on standard time. Firing a reminder at the nominal
    // hour would page the trader when nothing can be traded.
    test('Sydney Monday open clamps forward to the real reopen', () {
      final monday = nominalWindowForLocalDate(sessionById('sydney'), 2026, 1, 12);
      expect(monday.openUtc, utc('2026-01-11T20:00:00Z')); // Mon 00:00 UAE
      expect(effectiveOpenUtc(monday), utc('2026-01-11T22:00:00Z')); // Mon 02:00
    });

    test('a normal weekday open is left alone', () {
      final thursday = nominalWindowForLocalDate(sessionById('london'), 2026, 1, 15);
      expect(effectiveOpenUtc(thursday), thursday.openUtc);
    });
  });

  group('upcoming opens', () {
    test('skips weekends and stays ordered', () {
      // From Friday afternoon UAE, the next London opens are Mon/Tue/Wed --
      // never Saturday or Sunday.
      final opens = upcomingOpensUtc(
        sessionById('london'),
        utc('2026-01-16T12:00:00Z'),
        days: 5,
      );
      expect(opens, isNotEmpty);
      for (final open in opens) {
        expect(isForexOpenAt(open), isTrue, reason: '$open is outside the forex week');
      }
      final sorted = [...opens]..sort();
      expect(opens, sorted);
      expect(opens.first, utc('2026-01-19T08:00:00Z')); // Monday
    });

    test('nextOpenUtc agrees with the first upcoming open', () {
      final now = utc('2026-06-15T08:00:00Z');
      expect(
        nextOpenUtc(sessionById('newYork'), now),
        upcomingOpensUtc(sessionById('newYork'), now, days: 3).first,
      );
    });
  });
}
