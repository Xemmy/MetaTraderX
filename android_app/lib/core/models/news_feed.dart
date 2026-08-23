/// Closed, bridge-normalised impact rating (vps_bridge's
/// `schemas/types.ts` NewsImpact) -- this app never has to interpret a
/// vendor's own rating scheme.
enum NewsImpact {
  high,
  medium,
  low;

  static NewsImpact fromWire(String? value) => switch (value) {
        'high' => NewsImpact.high,
        'medium' => NewsImpact.medium,
        _ => NewsImpact.low,
      };

  String get label => switch (this) {
        NewsImpact.high => 'High',
        NewsImpact.medium => 'Medium',
        NewsImpact.low => 'Low',
      };
}

/// One scheduled economic-calendar entry (docs/NEWS_FEED_PLAN.md).
/// `actual`/`forecast`/`previous` are absent until the event has fired --
/// see [hasFired].
class CalendarEvent {
  const CalendarEvent({
    required this.at,
    required this.currency,
    required this.title,
    required this.impact,
    this.actual,
    this.forecast,
    this.previous,
  });

  factory CalendarEvent.fromJson(Map<String, dynamic> json) {
    return CalendarEvent(
      at: DateTime.fromMillisecondsSinceEpoch((json['at'] as num?)?.toInt() ?? 0, isUtc: true),
      currency: (json['currency'] as String? ?? '').toUpperCase(),
      title: json['title'] as String? ?? '',
      impact: NewsImpact.fromWire(json['impact'] as String?),
      actual: json['actual'] as String?,
      forecast: json['forecast'] as String?,
      previous: json['previous'] as String?,
    );
  }

  final DateTime at;
  final String currency;
  final String title;
  final NewsImpact impact;
  final String? actual;
  final String? forecast;
  final String? previous;

  /// Whether the event has already printed -- the panel renders a
  /// countdown to [at] when false, and actual/forecast/previous when true.
  bool get hasFired => actual != null;
}

/// One unscheduled headline (docs/NEWS_FEED_PLAN.md). [url] opens
/// externally -- there is no full article body on this payload by design.
class Headline {
  const Headline({required this.at, required this.source, required this.title, required this.url});

  factory Headline.fromJson(Map<String, dynamic> json) {
    return Headline(
      at: DateTime.fromMillisecondsSinceEpoch((json['at'] as num?)?.toInt() ?? 0, isUtc: true),
      source: json['source'] as String? ?? '',
      title: json['title'] as String? ?? '',
      url: json['url'] as String? ?? '',
    );
  }

  final DateTime at;
  final String source;
  final String title;
  final String url;
}

/// Bridge's reply to GET_NEWS -- one process-wide reading, identical for
/// every account (see [NewsFeedNotifier]'s doc comment for why this is a
/// standalone provider rather than living on `AccountSnapshot`).
///
/// `available: false` covers both "the bridge has no news provider
/// configured" and "configured, but nothing has been fetched successfully
/// yet" -- the panel shows one "not configured" empty state either way,
/// since neither is something the trader can act on. `stale: true` with
/// `available: true` is the normal degraded case: a vendor outage after a
/// successful fetch, still showing the last good read, flagged honestly.
class NewsFeed {
  const NewsFeed({
    required this.fetchedAt,
    required this.stale,
    required this.available,
    required this.events,
    required this.headlines,
  });

  factory NewsFeed.fromJson(Map<String, dynamic> json) {
    final eventsJson = json['events'];
    final headlinesJson = json['headlines'];
    return NewsFeed(
      fetchedAt: DateTime.fromMillisecondsSinceEpoch((json['fetchedAt'] as num?)?.toInt() ?? 0, isUtc: true),
      stale: json['stale'] as bool? ?? false,
      available: json['available'] as bool? ?? false,
      events: eventsJson is List
          ? [for (final e in eventsJson) if (e is Map) CalendarEvent.fromJson(e.cast<String, dynamic>())]
          : const [],
      headlines: headlinesJson is List
          ? [for (final h in headlinesJson) if (h is Map) Headline.fromJson(h.cast<String, dynamic>())]
          : const [],
    );
  }

  /// Before the first GET_NEWS reply has ever arrived, and after a
  /// NEWS_UNAVAILABLE error (no provider configured on the bridge at all --
  /// a different state from `available: false` on a real NewsFeed, which
  /// means "configured, nothing cached yet").
  static final NewsFeed unconfigured = NewsFeed(
    fetchedAt: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    stale: false,
    available: false,
    events: const [],
    headlines: const [],
  );

  final DateTime fetchedAt;
  final bool stale;
  final bool available;
  final List<CalendarEvent> events;
  final List<Headline> headlines;

  bool get isEmpty => events.isEmpty && headlines.isEmpty;
}
