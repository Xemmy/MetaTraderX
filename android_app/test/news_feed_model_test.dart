import 'package:android_app/core/models/news_feed.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('NewsImpact.fromWire', () {
    test('parses the three known values', () {
      expect(NewsImpact.fromWire('high'), NewsImpact.high);
      expect(NewsImpact.fromWire('medium'), NewsImpact.medium);
      expect(NewsImpact.fromWire('low'), NewsImpact.low);
    });

    test('an unrecognised or missing value falls back to low rather than throwing', () {
      expect(NewsImpact.fromWire('extreme'), NewsImpact.low);
      expect(NewsImpact.fromWire(null), NewsImpact.low);
    });
  });

  group('CalendarEvent.fromJson', () {
    test('parses a fired event with actual/forecast/previous', () {
      final event = CalendarEvent.fromJson({
        'at': 1700000000000,
        'currency': 'usd',
        'title': 'CPI m/m',
        'impact': 'high',
        'actual': '3.1%',
        'forecast': '3.0%',
        'previous': '2.9%',
      });

      expect(event.at, DateTime.fromMillisecondsSinceEpoch(1700000000000, isUtc: true));
      expect(event.currency, 'USD');
      expect(event.title, 'CPI m/m');
      expect(event.impact, NewsImpact.high);
      expect(event.hasFired, isTrue);
      expect(event.actual, '3.1%');
    });

    test('an event that has not fired yet has null actual/forecast/previous', () {
      final event = CalendarEvent.fromJson({'at': 1700000000000, 'currency': 'EUR', 'title': 'ECB rate decision', 'impact': 'high'});
      expect(event.hasFired, isFalse);
      expect(event.actual, isNull);
      expect(event.forecast, isNull);
      expect(event.previous, isNull);
    });

    test('missing fields degrade to empty strings rather than throwing', () {
      final event = CalendarEvent.fromJson(const {});
      expect(event.currency, '');
      expect(event.title, '');
      expect(event.impact, NewsImpact.low);
    });
  });

  group('Headline.fromJson', () {
    test('parses a well-formed headline', () {
      final headline = Headline.fromJson({
        'at': 1700000000000,
        'source': 'Example Wire',
        'title': 'Fed holds rates steady',
        'url': 'https://example.com/a',
      });
      expect(headline.source, 'Example Wire');
      expect(headline.title, 'Fed holds rates steady');
      expect(headline.url, 'https://example.com/a');
    });

    test('missing fields degrade to empty strings rather than throwing', () {
      final headline = Headline.fromJson(const {});
      expect(headline.source, '');
      expect(headline.title, '');
      expect(headline.url, '');
    });
  });

  group('NewsFeed.fromJson', () {
    test('parses events and headlines together', () {
      final feed = NewsFeed.fromJson({
        'fetchedAt': 1700000000000,
        'stale': false,
        'available': true,
        'events': [
          {'at': 1700000000000, 'currency': 'USD', 'title': 'CPI', 'impact': 'high'},
        ],
        'headlines': [
          {'at': 1700000000000, 'source': 'Wire', 'title': 'Headline', 'url': 'https://example.com'},
        ],
      });

      expect(feed.available, isTrue);
      expect(feed.stale, isFalse);
      expect(feed.events, hasLength(1));
      expect(feed.headlines, hasLength(1));
      expect(feed.isEmpty, isFalse);
    });

    test('a missing events/headlines list degrades to empty lists, not a throw', () {
      final feed = NewsFeed.fromJson(const {'fetchedAt': 0, 'stale': false, 'available': false});
      expect(feed.events, isEmpty);
      expect(feed.headlines, isEmpty);
      expect(feed.isEmpty, isTrue);
    });

    test('a malformed entry inside the lists is skipped rather than throwing', () {
      final feed = NewsFeed.fromJson({
        'fetchedAt': 0,
        'stale': false,
        'available': true,
        'events': [
          {'at': 1, 'currency': 'USD', 'title': 'Good', 'impact': 'low'},
          'not a map',
          42,
        ],
        'headlines': [
          'not a map',
        ],
      });
      expect(feed.events, hasLength(1));
      expect(feed.headlines, isEmpty);
    });
  });

  group('NewsFeed.unconfigured', () {
    test('is unavailable, not stale, and empty', () {
      final feed = NewsFeed.unconfigured;
      expect(feed.available, isFalse);
      expect(feed.stale, isFalse);
      expect(feed.isEmpty, isTrue);
    });
  });
}
