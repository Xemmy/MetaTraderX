import 'package:android_app/core/models/news_feed.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/features/activity/state/news_feed_provider.dart';
import 'package:android_app/features/activity/widgets/news_panel.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Exposes NewsFeedNotifier's otherwise-protected `state` setter to this
/// test, the same way [structure_rerun_test.dart] drives its screen off a
/// writable source rather than a live socket -- there is no fake
/// [WebSocketService] server in this suite, and NewsFeedNotifier only ever
/// changes state in response to a message that service would have to
/// actually deliver.
class _TestNewsFeedNotifier extends NewsFeedNotifier {
  _TestNewsFeedNotifier() : super(WebSocketService());

  void emit(NewsFeed feed) => state = feed;
}

CalendarEvent _event({String currency = 'USD', String title = 'CPI m/m', NewsImpact impact = NewsImpact.high}) {
  return CalendarEvent(at: DateTime.now().add(const Duration(hours: 1)), currency: currency, title: title, impact: impact);
}

Headline _headline({String title = 'Fed holds rates steady'}) {
  return Headline(at: DateTime.now(), source: 'Example Wire', title: title, url: 'https://example.com/a');
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  late _TestNewsFeedNotifier notifier;

  Widget pumpable(Widget child) {
    notifier = _TestNewsFeedNotifier();
    return ProviderScope(
      overrides: [
        webSocketServiceProvider.overrideWithValue(WebSocketService()),
        newsFeedProvider.overrideWith((ref) => notifier),
      ],
      child: MaterialApp(home: Scaffold(body: SingleChildScrollView(child: child))),
    );
  }

  testWidgets('an unconfigured bridge states so plainly, not a blank panel', (tester) async {
    await tester.pumpWidget(pumpable(const NewsPanel()));
    await tester.pumpAndSettle();

    expect(find.textContaining('not available from this bridge'), findsOneWidget);
  });

  testWidgets('renders a calendar row and a headline row once the feed arrives', (tester) async {
    await tester.pumpWidget(pumpable(const NewsPanel()));
    await tester.pumpAndSettle();

    notifier.emit(
      NewsFeed(fetchedAt: DateTime.now(), stale: false, available: true, events: [_event()], headlines: [_headline()]),
    );
    await tester.pumpAndSettle();

    expect(find.text('CPI m/m'), findsOneWidget);
    expect(find.text('Fed holds rates steady'), findsOneWidget);
    expect(find.textContaining('not available from this bridge'), findsNothing);
  });

  testWidgets('an available-but-empty feed reads differently from unconfigured', (tester) async {
    await tester.pumpWidget(pumpable(const NewsPanel()));
    await tester.pumpAndSettle();

    notifier.emit(NewsFeed(fetchedAt: DateTime.now(), stale: false, available: true, events: const [], headlines: const []));
    await tester.pumpAndSettle();

    expect(find.textContaining('not available from this bridge'), findsNothing);
    expect(find.textContaining('Nothing on the calendar'), findsOneWidget);
  });

  testWidgets('a stale reading shows its age but keeps the data on screen', (tester) async {
    await tester.pumpWidget(pumpable(const NewsPanel()));
    await tester.pumpAndSettle();

    notifier.emit(
      NewsFeed(
        fetchedAt: DateTime.now().subtract(const Duration(hours: 1)),
        stale: true,
        available: true,
        events: [_event()],
        headlines: const [],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Last updated'), findsOneWidget);
    expect(find.text('CPI m/m'), findsOneWidget);
  });

  testWidgets('impact and currency render on a calendar row', (tester) async {
    await tester.pumpWidget(pumpable(const NewsPanel()));
    await tester.pumpAndSettle();

    notifier.emit(
      NewsFeed(fetchedAt: DateTime.now(), stale: false, available: true, events: [_event(currency: 'EUR')], headlines: const []),
    );
    await tester.pumpAndSettle();

    expect(find.text('EUR'), findsOneWidget);
    expect(find.text('High'), findsOneWidget);
  });

  testWidgets('a "See all" tile appears once more than the panel cap is available', (tester) async {
    await tester.pumpWidget(pumpable(const NewsPanel()));
    await tester.pumpAndSettle();

    final headlines = List.generate(10, (i) => _headline(title: 'Headline $i'));
    notifier.emit(NewsFeed(fetchedAt: DateTime.now(), stale: false, available: true, events: const [], headlines: headlines));
    await tester.pumpAndSettle();

    expect(find.text('See all'), findsOneWidget);
    // Capped at 6: the 7th+ headline must not render inline.
    expect(find.text('Headline 6'), findsNothing);
  });

  testWidgets('the FeatureInfoIcon discloses the data source and that this is display-only', (tester) async {
    await tester.pumpWidget(pumpable(const NewsPanel()));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('About News'));
    await tester.pumpAndSettle();

    expect(find.textContaining('third-party data source'), findsOneWidget);
    expect(find.textContaining('Nothing here trades'), findsOneWidget);
  });
}
