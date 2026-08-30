import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/market/market_session.dart';
import '../../../core/market/session_clock.dart';
import '../../../core/notifications/session_reminder_scheduler.dart';
import '../../../core/settings/session_prefs_repository.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/theme_context.dart';
import '../../../widgets/app_card.dart';
import '../../../widgets/status_pill.dart';
import '../widgets/session_timeline_bar.dart';

/// Formats a signed UTC offset the way a trader writes it: `GMT+4`,
/// `GMT-3:30`.
String formatGmtOffset(Duration offset) {
  final sign = offset.isNegative ? '-' : '+';
  final abs = offset.abs();
  final hours = abs.inHours;
  final minutes = abs.inMinutes % 60;
  return minutes == 0 ? 'GMT$sign$hours' : 'GMT$sign$hours:${_pad(minutes)}';
}

String _pad(int v) => v.toString().padLeft(2, '0');

/// `HH:MM` in device-local time.
String localHhmm(DateTime instantUtc) {
  final t = instantUtc.toLocal();
  return '${_pad(t.hour)}:${_pad(t.minute)}';
}

/// A coarse countdown: `6h 01m`, or `47s` inside the last minute so a
/// ticking clock doesn't sit on `0h 00m`.
String formatCountdown(Duration d) {
  if (d.isNegative) return '--';
  if (d.inMinutes < 1) return '${d.inSeconds}s';
  final hours = d.inHours;
  final minutes = d.inMinutes % 60;
  if (hours == 0) return '${minutes}m';
  return '${hours}h ${_pad(minutes)}m';
}

/// The Market Sessions screen: when each forex session opens in the
/// trader's own timezone, when London and New York overlap, and per-session
/// reminders.
///
/// Every time on this screen is derived from the IANA database at render
/// time (`core/market/session_clock.dart`) rather than from stored offsets.
/// Sydney, London and New York change daylight saving on different dates,
/// so the windows genuinely move relative to each other several times a
/// year -- and the London/New York overlap is five hours, not four, for
/// about a month of it.
class MarketSessionsScreen extends ConsumerStatefulWidget {
  const MarketSessionsScreen({super.key});

  @override
  ConsumerState<MarketSessionsScreen> createState() => _MarketSessionsScreenState();
}

class _MarketSessionsScreenState extends ConsumerState<MarketSessionsScreen> {
  Timer? _ticker;
  ReminderPrecision? _precision;

  @override
  void initState() {
    super.initState();
    // One second, because the hero is a live countdown. Cheap: the whole
    // screen is a few dozen widgets and nothing here touches the network.
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  Future<void> _onToggle(MarketSession session, bool enabled) async {
    final notifier = ref.read(sessionPrefsProvider.notifier);
    final service = ref.read(sessionReminderServiceProvider);

    var precision = _precision;
    if (enabled && precision != ReminderPrecision.exact) {
      // Asked at the first moment there is a reason to ask. The app's other
      // notification-permission request only runs behind the background
      // keep-alive path, so on a fresh install this may be the only prompt
      // the trader ever sees -- without it, reminders would silently do
      // nothing.
      precision = await service.requestPermissions();
      if (!mounted) return;
      setState(() => _precision = precision);
    }

    notifier.setEnabled(session.id, enabled);
    await service.reschedule(
      prefs: ref.read(sessionPrefsProvider),
      precision: precision ?? ReminderPrecision.approximate,
    );
  }

  Future<void> _onLeadChanged(MarketSession session, SessionLeadTime lead) async {
    ref.read(sessionPrefsProvider.notifier).setLead(session.id, lead);
    await ref.read(sessionReminderServiceProvider).reschedule(
          prefs: ref.read(sessionPrefsProvider),
          precision: _precision ?? ReminderPrecision.approximate,
        );
  }

  @override
  Widget build(BuildContext context) {
    final nowUtc = DateTime.now().toUtc();
    final offset = deviceOffsetAt(nowUtc);
    final windows = windowsForLocalDay(nowUtc);
    final overlap = overlapForLocalDay(nowUtc);
    final marketOpen = isForexOpenAt(nowUtc);
    final prefs = ref.watch(sessionPrefsProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('Market Sessions')),
      body: SafeArea(
        child: ListView(
          padding: AppSpacing.pagePadding,
          children: [
            _HeroCard(nowUtc: nowUtc, marketOpen: marketOpen, windows: windows),
            AppSpacing.gapLg,
            Text(
              'Today — your local time (${formatGmtOffset(offset)})',
              style: context.text.labelMedium?.copyWith(color: context.tokens.textSecondary),
            ),
            AppSpacing.gapSm,
            _SessionTable(nowUtc: nowUtc, windows: windows, overlap: overlap),
            if (overlap != null) ...[
              AppSpacing.gapMd,
              _OverlapCard(nowUtc: nowUtc, overlap: overlap),
            ],
            AppSpacing.gapLg,
            Text(
              'Session reminders',
              style: context.text.labelMedium?.copyWith(color: context.tokens.textSecondary),
            ),
            AppSpacing.gapSm,
            _PrecisionNote(precision: _precision),
            AppCard(
              child: Column(
                children: [
                  for (var i = 0; i < kMarketSessions.length; i++) ...[
                    if (i > 0) Divider(height: AppSpacing.lg, color: context.tokens.border),
                    _ReminderRow(
                      session: kMarketSessions[i],
                      pref: prefs[kMarketSessions[i].id] ??
                          const SessionReminderPref(
                            enabled: SessionPrefsRepository.defaultEnabled,
                            lead: SessionPrefsRepository.defaultLead,
                          ),
                      nextOpenUtc: nextOpenUtc(kMarketSessions[i], nowUtc),
                      nowUtc: nowUtc,
                      onToggle: (v) => _onToggle(kMarketSessions[i], v),
                      onLeadChanged: (v) => _onLeadChanged(kMarketSessions[i], v),
                    ),
                  ],
                ],
              ),
            ),
            AppSpacing.gapMd,
            Text(
              'Session hours follow the common retail convention and are indicative — '
              'brokers differ by an hour here and there. Times adjust automatically for '
              'each market’s own daylight saving.',
              style: context.text.bodySmall?.copyWith(color: context.tokens.textSecondary),
            ),
            AppSpacing.gapXl,
          ],
        ),
      ),
    );
  }
}

class _HeroCard extends StatelessWidget {
  const _HeroCard({
    required this.nowUtc,
    required this.marketOpen,
    required this.windows,
  });

  final DateTime nowUtc;
  final bool marketOpen;
  final List<SessionWindow> windows;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;

    String caption;
    String value;
    if (!marketOpen) {
      caption = 'Markets closed — forex reopens in';
      value = formatCountdown(nextForexOpenUtc(nowUtc).difference(nowUtc));
    } else {
      // Next open across all sessions, so the hero and the rows below can
      // never disagree about what is coming next.
      DateTime? soonest;
      MarketSession? soonestSession;
      for (final session in kMarketSessions) {
        final open = nextOpenUtc(session, nowUtc);
        if (open == null) continue;
        if (soonest == null || open.isBefore(soonest)) {
          soonest = open;
          soonestSession = session;
        }
      }
      if (soonest == null || soonestSession == null) {
        caption = 'Markets open';
        value = '--';
      } else {
        caption = '${soonestSession.name} opens in';
        value = formatCountdown(soonest.difference(nowUtc));
      }
    }

    final openNow = windows.where((w) => w.isOpenAt(nowUtc)).map((w) => w.session.name).toList();

    return AppCard(
      child: Column(
        children: [
          Text(
            caption,
            textAlign: TextAlign.center,
            style: context.text.bodyMedium?.copyWith(color: tokens.textSecondary),
          ),
          AppSpacing.gapXs,
          // Plain displaySmall, not the accent colour. displaySmall already
          // carries textPrimary and tabular figures, and it is what
          // _EquityHero uses for the Dashboard's headline figure. The cyan
          // this screen uses as its accent is #00BCD4, which lands at about
          // 2:1 against the light theme's white surface -- fine for a pill
          // or an icon sitting on a tinted fill, unreadable as the largest
          // text on the screen (docs/DESIGN_SYSTEM.md rule 7).
          Text(value, style: context.text.displaySmall),
          AppSpacing.gapSm,
          Text(
            openNow.isEmpty ? 'No session open right now' : 'Open now: ${openNow.join(', ')}',
            textAlign: TextAlign.center,
            style: context.text.bodySmall?.copyWith(color: tokens.textSecondary),
          ),
        ],
      ),
    );
  }
}

class _SessionTable extends StatelessWidget {
  const _SessionTable({
    required this.nowUtc,
    required this.windows,
    required this.overlap,
  });

  final DateTime nowUtc;
  final List<SessionWindow> windows;
  final InstantRange? overlap;

  @override
  Widget build(BuildContext context) {
    final localNow = nowUtc.toLocal();
    final dayStart = DateTime(localNow.year, localNow.month, localNow.day);
    final nowFraction = dayFraction(localNow, dayStart);

    final overlapGeometry = overlap == null
        ? null
        : barGeometry(
            openLocal: overlap!.startUtc.toLocal(),
            closeLocal: overlap!.endUtc.toLocal(),
            dayStart: dayStart,
          );

    return AppCard(
      child: Column(
        children: [
          for (var i = 0; i < windows.length; i++) ...[
            if (i > 0) AppSpacing.gapMd,
            _SessionRow(
              window: windows[i],
              nowUtc: nowUtc,
              dayStart: dayStart,
              nowFraction: nowFraction,
              // Only the two sessions that actually make up the overlap get
              // the band; drawing it on Sydney or Tokyo would imply their
              // hours have something to do with it.
              overlap: _isOverlapSession(windows[i]) ? overlapGeometry : null,
            ),
          ],
          AppSpacing.gapSm,
          // One axis for the whole column, full width because the tracks are
          // now full width too.
          const SessionHourAxis(),
        ],
      ),
    );
  }

  static bool _isOverlapSession(SessionWindow w) =>
      w.session.id == kOverlapFirstSessionId || w.session.id == kOverlapSecondSessionId;
}

class _SessionRow extends StatelessWidget {
  const _SessionRow({
    required this.window,
    required this.nowUtc,
    required this.dayStart,
    required this.nowFraction,
    this.overlap,
  });

  final SessionWindow window;
  final DateTime nowUtc;
  final DateTime dayStart;
  final double nowFraction;
  final SessionBarGeometry? overlap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final open = window.isOpenAt(nowUtc);
    final accent = open ? tokens.positive : AppColors.categoryCyan;
    final range = '${localHhmm(window.openUtc)}–${localHhmm(window.closeUtc)}';
    final geometry = barGeometry(
      openLocal: window.openUtc.toLocal(),
      closeLocal: window.closeUtc.toLocal(),
      dayStart: dayStart,
    );

    // While a session is open, the number the trader actually wants is how
    // much of it is left -- not that it is open, which the pill colour
    // already says.
    final status = open
        ? 'Closes in ${formatCountdown(window.closeUtc.difference(nowUtc))}'
        : 'Closed';

    // Two lines instead of three fixed-width columns. The old layout pinned
    // the name and time columns at 76px and 96px, which clipped at large
    // system text scales and left the track cramped on a narrow phone.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                window.session.name,
                overflow: TextOverflow.ellipsis,
                style: context.text.titleSmall,
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Text(
              range,
              style: context.text.bodySmall?.copyWith(
                color: tokens.textSecondary,
                fontFeatures: AppTypography.numericFeatures,
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            StatusPill(label: status, accent: accent),
          ],
        ),
        AppSpacing.gapXs,
        SessionTimelineBar(
          geometry: geometry,
          nowFraction: nowFraction,
          accent: accent,
          overlap: overlap,
          semanticsLabel: '${window.session.name} $range, $status',
        ),
      ],
    );
  }
}

class _OverlapCard extends StatelessWidget {
  const _OverlapCard({required this.nowUtc, required this.overlap});

  final DateTime nowUtc;
  final InstantRange overlap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final live = overlap.contains(nowUtc);
    final hours = overlap.length.inMinutes / 60;
    final hoursLabel = hours == hours.roundToDouble()
        ? '${hours.round()}h'
        : '${hours.toStringAsFixed(1)}h';

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('London–New York overlap', style: context.text.titleSmall),
              ),
              const SizedBox(width: AppSpacing.xs),
              StatusPill(
                label: live ? 'Live' : hoursLabel,
                accent: live ? tokens.positive : AppColors.categoryCyan,
              ),
            ],
          ),
          AppSpacing.gapXs,
          Text(
            '${localHhmm(overlap.startUtc)}–${localHhmm(overlap.endUtc)} · $hoursLabel',
            style: context.text.bodyMedium?.copyWith(
              color: tokens.textPrimary,
              fontFeatures: AppTypography.numericFeatures,
            ),
          ),
          AppSpacing.gapXs,
          Text(
            'The highest-volume window of the day. Its length is computed, not fixed — '
            'it stretches to five hours for about a month a year, while US and European '
            'daylight saving are out of step.',
            style: context.text.bodySmall?.copyWith(color: tokens.textSecondary),
          ),
        ],
      ),
    );
  }
}

class _PrecisionNote extends StatelessWidget {
  const _PrecisionNote({required this.precision});

  final ReminderPrecision? precision;

  @override
  Widget build(BuildContext context) {
    if (precision == null || precision == ReminderPrecision.exact) {
      return const SizedBox.shrink();
    }
    final tokens = context.tokens;
    final blocked = precision == ReminderPrecision.blocked;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Text(
        blocked
            ? 'Notifications are turned off for MetaTraderX, so no reminder will arrive. '
                'Enable them in your system settings.'
            : 'Exact alarms are not permitted, so reminders may arrive a few minutes late.',
        style: context.text.bodySmall?.copyWith(
          color: blocked ? tokens.negative : tokens.textSecondary,
        ),
      ),
    );
  }
}

class _ReminderRow extends StatelessWidget {
  const _ReminderRow({
    required this.session,
    required this.pref,
    required this.nextOpenUtc,
    required this.nowUtc,
    required this.onToggle,
    required this.onLeadChanged,
  });

  final MarketSession session;
  final SessionReminderPref pref;
  final DateTime? nextOpenUtc;
  final DateTime nowUtc;
  final ValueChanged<bool> onToggle;
  final ValueChanged<SessionLeadTime> onLeadChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final subtitle = nextOpenUtc == null
        ? 'No open scheduled'
        : 'opens in ${formatCountdown(nextOpenUtc!.difference(nowUtc))}';

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.notifications_none, size: 20, color: tokens.textSecondary),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(session.name, style: context.text.titleSmall),
              Text(
                subtitle,
                style: context.text.bodySmall?.copyWith(
                  color: tokens.textSecondary,
                  fontFeatures: AppTypography.numericFeatures,
                ),
              ),
              if (pref.enabled) ...[
                AppSpacing.gapXs,
                DropdownButton<SessionLeadTime>(
                  value: pref.lead,
                  isDense: true,
                  underline: const SizedBox.shrink(),
                  style: context.text.bodySmall?.copyWith(color: tokens.textPrimary),
                  items: [
                    for (final lead in SessionLeadTime.values)
                      DropdownMenuItem(value: lead, child: Text(lead.label)),
                  ],
                  onChanged: (v) {
                    if (v != null) onLeadChanged(v);
                  },
                ),
              ],
            ],
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Switch(value: pref.enabled, onChanged: onToggle),
      ],
    );
  }
}
