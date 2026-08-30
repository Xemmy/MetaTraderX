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
            _SessionTable(nowUtc: nowUtc, windows: windows),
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
          Text(
            value,
            style: context.text.displaySmall?.copyWith(
              color: AppColors.categoryCyan,
              fontFeatures: AppTypography.numericFeatures,
            ),
          ),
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
  const _SessionTable({required this.nowUtc, required this.windows});

  final DateTime nowUtc;
  final List<SessionWindow> windows;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final localNow = nowUtc.toLocal();
    final dayStart = DateTime(localNow.year, localNow.month, localNow.day);
    final nowFraction = dayFraction(localNow, dayStart);

    return AppCard(
      child: Column(
        children: [
          for (final window in windows) ...[
            _SessionRow(
              window: window,
              nowUtc: nowUtc,
              dayStart: dayStart,
              nowFraction: nowFraction,
            ),
            AppSpacing.gapSm,
          ],
          // Hour axis, so the bars above are readable as times rather than
          // as abstract proportions. Inset by exactly the two label columns
          // so "00" sits under the left edge of the tracks.
          Padding(
            padding: const EdgeInsets.only(
              left: _SessionRow.nameColumnWidth + _SessionRow.rangeColumnWidth,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                for (final label in ['00', '06', '12', '18', '24'])
                  Text(
                    label,
                    style: context.text.labelSmall?.copyWith(
                      color: tokens.textSecondary,
                      fontFeatures: AppTypography.numericFeatures,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SessionRow extends StatelessWidget {
  const _SessionRow({
    required this.window,
    required this.nowUtc,
    required this.dayStart,
    required this.nowFraction,
  });

  final SessionWindow window;
  final DateTime nowUtc;
  final DateTime dayStart;
  final double nowFraction;

  /// Fixed label columns so every row's track starts at the same x and the
  /// hour axis under them lines up. Referenced by [_SessionTable]'s axis
  /// padding rather than duplicated as a literal there.
  static const double nameColumnWidth = 76;
  static const double rangeColumnWidth = 96;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final open = window.isOpenAt(nowUtc);
    final geometry = barGeometry(
      openLocal: window.openUtc.toLocal(),
      closeLocal: window.closeUtc.toLocal(),
      dayStart: dayStart,
    );

    return Row(
      children: [
        SizedBox(
          width: nameColumnWidth,
          child: Row(
            children: [
              Container(
                width: AppSpacing.sm,
                height: AppSpacing.sm,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: open ? tokens.positive : tokens.textSecondary,
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: Text(
                  window.session.name,
                  overflow: TextOverflow.ellipsis,
                  style: context.text.titleSmall,
                ),
              ),
            ],
          ),
        ),
        SizedBox(
          width: rangeColumnWidth,
          child: Text(
            '${localHhmm(window.openUtc)}–${localHhmm(window.closeUtc)}',
            style: context.text.bodySmall?.copyWith(
              color: tokens.textSecondary,
              fontFeatures: AppTypography.numericFeatures,
            ),
          ),
        ),
        Expanded(
          child: SessionTimelineBar(
            geometry: geometry,
            nowFraction: nowFraction,
            accent: open ? tokens.positive : AppColors.categoryCyan,
          ),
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
