import 'package:android_app/core/market/market_session.dart';
import 'package:android_app/core/notifications/session_reminder_scheduler.dart';
import 'package:android_app/core/settings/session_prefs_repository.dart';
import 'package:android_app/core/theme/app_colors.dart';
import 'package:android_app/features/market/screens/market_sessions_screen.dart';
import 'package:android_app/features/market/widgets/session_timeline_bar.dart';
import 'package:android_app/widgets/status_pill.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tzdata;

/// Stands in for the real service so no test touches a platform channel.
/// Records what it was asked to do, so the toggle tests can assert the
/// reminder was actually re-armed rather than just that a switch flipped.
class _FakeReminderService extends SessionReminderService {
  ReminderPrecision granted = ReminderPrecision.exact;
  int permissionRequests = 0;
  int rescheduleCalls = 0;
  Map<String, SessionReminderPref>? lastPrefs;

  @override
  Future<ReminderPrecision> requestPermissions() async {
    permissionRequests++;
    return granted;
  }

  @override
  Future<void> reschedule({
    required Map<String, SessionReminderPref> prefs,
    required ReminderPrecision precision,
    DateTime? nowUtc,
  }) async {
    rescheduleCalls++;
    lastPrefs = prefs;
  }

  @override
  Future<void> cancelAll() async {}
}

void main() {
  setUpAll(() {
    tzdata.initializeTimeZones();
    final view = TestWidgetsFlutterBinding.ensureInitialized().platformDispatcher.views.first;
    view.physicalSize = const Size(1200, 4000);
    view.devicePixelRatio = 1.0;
  });

  tearDownAll(() {
    final view = TestWidgetsFlutterBinding.ensureInitialized().platformDispatcher.views.first;
    view.resetPhysicalSize();
    view.resetDevicePixelRatio();
  });

  setUp(() => SharedPreferences.setMockInitialValues(const {}));

  late _FakeReminderService service;

  Widget screen() {
    service = _FakeReminderService();
    return ProviderScope(
      overrides: [sessionReminderServiceProvider.overrideWithValue(service)],
      child: const MaterialApp(home: MarketSessionsScreen()),
    );
  }

  testWidgets('lists every session with a timeline bar', (tester) async {
    await tester.pumpWidget(screen());
    await tester.pump();

    for (final session in kMarketSessions) {
      expect(find.text(session.name), findsWidgets, reason: '${session.name} missing');
    }
    // One bar per session shown for the current local day.
    expect(find.byType(SessionTimelineBar), findsWidgets);
  });

  // Sydney -> Tokyo -> London -> New York, the conventional reading order.
  // Deliberately not "chronological", which would depend on the device's
  // own timezone: on a UTC device London's window starts earliest in the
  // day, on a UAE device Sydney's does.
  testWidgets('sessions are listed in their fixed east-to-west order', (tester) async {
    await tester.pumpWidget(screen());
    await tester.pump();

    // The table renders each name once; the reminders list renders them
    // again below it. Compare the first occurrence of each.
    double topOf(String name) => tester.getTopLeft(find.text(name).first).dy;

    expect(topOf('Sydney'), lessThan(topOf('Tokyo')));
    expect(topOf('Tokyo'), lessThan(topOf('London')));
    expect(topOf('London'), lessThan(topOf('New York')));
  });

  testWidgets('every session row carries a status pill and a labelled track', (tester) async {
    await tester.pumpWidget(screen());
    await tester.pump();

    // One pill per session in the table, plus the overlap card's own.
    final pills = tester.widgetList<StatusPill>(find.byType(StatusPill)).toList();
    expect(pills.length, greaterThanOrEqualTo(kMarketSessions.length));

    // Read the label off the widget rather than through find.bySemanticsLabel,
    // which walks the semantics tree and would need tester.ensureSemantics().
    final labels = tester
        .widgetList<SessionTimelineBar>(find.byType(SessionTimelineBar))
        .map((b) => b.semanticsLabel)
        .toList();
    expect(labels, isNotEmpty);
    for (final session in kMarketSessions) {
      expect(
        labels.any((l) => l != null && l.startsWith('${session.name} ')),
        isTrue,
        reason: '${session.name} track has no screen-reader label',
      );
    }
  });

  // The old layout spread the axis with MainAxisAlignment.spaceBetween under
  // a fixed left inset, so the labels only approximately matched the hours
  // beneath them.
  testWidgets('renders an hour axis once for the whole table', (tester) async {
    await tester.pumpWidget(screen());
    await tester.pump();

    expect(find.byType(SessionHourAxis), findsOneWidget);
    for (final label in ['00', '06', '12', '18', '24']) {
      expect(find.text(label), findsWidgets, reason: 'axis label $label missing');
    }
  });

  // Rule 7 in docs/DESIGN_SYSTEM.md: check both themes. The screen's cyan
  // accent is ~2:1 on the light theme's white surface, so the largest figure
  // must not be painted with it.
  testWidgets('the hero countdown is not painted in the accent colour', (tester) async {
    await tester.pumpWidget(screen());
    await tester.pump();

    final heroes = tester
        .widgetList<Text>(find.byType(Text))
        .where((t) => t.style?.fontSize != null && t.style!.fontSize! >= 28)
        .toList();
    // Without this the loop below can pass by finding nothing at all.
    expect(heroes, isNotEmpty, reason: 'no hero-sized figure found to check');
    for (final hero in heroes) {
      expect(
        hero.style?.color,
        isNot(AppColors.categoryCyan),
        reason: 'hero figure uses the low-contrast accent colour',
      );
    }
  });

  testWidgets('shows the device timezone in the header', (tester) async {
    await tester.pumpWidget(screen());
    await tester.pump();
    expect(find.textContaining('your local time (GMT'), findsOneWidget);
  });

  testWidgets('states that session hours are indicative', (tester) async {
    await tester.pumpWidget(screen());
    await tester.pump();
    expect(find.textContaining('indicative'), findsOneWidget);
  });

  testWidgets('one reminder switch per session, all off by default', (tester) async {
    await tester.pumpWidget(screen());
    await tester.pump();

    final switches = find.byType(Switch);
    expect(switches, findsNWidgets(kMarketSessions.length));
    for (var i = 0; i < kMarketSessions.length; i++) {
      expect(tester.widget<Switch>(switches.at(i)).value, isFalse);
    }
  });

  testWidgets('enabling a reminder asks for permission and re-arms', (tester) async {
    await tester.pumpWidget(screen());
    await tester.pump();

    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();

    expect(service.permissionRequests, 1);
    expect(service.rescheduleCalls, 1);
    expect(tester.widget<Switch>(find.byType(Switch).first).value, isTrue);
    // The prefs handed to the scheduler must reflect the new state, not the
    // pre-tap one -- getting this wrong arms nothing while the UI says it did.
    expect(service.lastPrefs?[kMarketSessions.first.id]?.enabled, isTrue);
  });

  testWidgets('the lead-time picker only appears once a reminder is on', (tester) async {
    await tester.pumpWidget(screen());
    await tester.pump();
    expect(find.byType(DropdownButton<SessionLeadTime>), findsNothing);

    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();
    expect(find.byType(DropdownButton<SessionLeadTime>), findsOneWidget);
  });

  testWidgets('warns when exact alarms were refused', (tester) async {
    await tester.pumpWidget(screen());
    await tester.pump();
    service.granted = ReminderPrecision.approximate;

    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();

    expect(find.textContaining('may arrive a few minutes late'), findsOneWidget);
  });

  testWidgets('says plainly when notifications are blocked outright', (tester) async {
    await tester.pumpWidget(screen());
    await tester.pump();
    service.granted = ReminderPrecision.blocked;

    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();

    expect(find.textContaining('no reminder will arrive'), findsOneWidget);
  });

  group('formatters', () {
    test('GMT offsets render the way a trader writes them', () {
      expect(formatGmtOffset(const Duration(hours: 4)), 'GMT+4');
      expect(formatGmtOffset(const Duration(hours: -5)), 'GMT-5');
      expect(formatGmtOffset(const Duration(hours: 5, minutes: 30)), 'GMT+5:30');
      expect(formatGmtOffset(Duration.zero), 'GMT+0');
    });

    test('countdowns stay readable at every scale', () {
      expect(formatCountdown(const Duration(seconds: 47)), '47s');
      expect(formatCountdown(const Duration(minutes: 42)), '42m');
      expect(formatCountdown(const Duration(hours: 6, minutes: 1)), '6h 01m');
      expect(formatCountdown(const Duration(seconds: -5)), '--');
    });
  });
}
