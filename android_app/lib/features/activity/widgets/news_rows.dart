import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/models/news_feed.dart';
import '../../../core/theme/theme_context.dart';
import '../../../widgets/status_pill.dart';

/// One calendar row: time (or countdown for an event that hasn't fired),
/// currency, event name, impact badge, and actual/forecast/previous once it
/// has. Shared between [NewsPanel] (capped) and the full News screen
/// (uncapped) so the two never drift in how a row reads.
class CalendarEventRow extends StatelessWidget {
  const CalendarEventRow({super.key, required this.event});

  final CalendarEvent event;

  Color _impactColor(BuildContext context) => switch (event.impact) {
        NewsImpact.high => context.tokens.negative,
        NewsImpact.medium => context.tokens.brand,
        NewsImpact.low => context.tokens.textSecondary,
      };

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 56,
            child: Text(calendarTimeLabel(event), style: context.text.bodySmall?.copyWith(color: tokens.textSecondary)),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 36,
            child: Text(event.currency, style: context.text.bodySmall?.copyWith(fontWeight: FontWeight.w700)),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(event.title, style: context.text.bodyMedium),
                if (event.hasFired) ...[
                  const SizedBox(height: 2),
                  Text(_resultLine(event), style: context.text.bodySmall?.copyWith(color: tokens.textSecondary)),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          StatusPill(label: event.impact.label, accent: _impactColor(context)),
        ],
      ),
    );
  }

  String _resultLine(CalendarEvent e) {
    final parts = <String>[];
    if (e.actual != null) parts.add('actual ${e.actual}');
    if (e.forecast != null) parts.add('forecast ${e.forecast}');
    if (e.previous != null) parts.add('previous ${e.previous}');
    return parts.join(' · ');
  }
}

/// One headline row: source, relative timestamp, title. Tapping opens the
/// article externally -- there is no full article body on this payload by
/// design (docs/NEWS_FEED_PLAN.md's "Headlines link out; they are not
/// reproduced in full").
class HeadlineRow extends StatelessWidget {
  const HeadlineRow({super.key, required this.headline});

  final Headline headline;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return InkWell(
      onTap: () => _open(context),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(headline.title, style: context.text.bodyMedium),
                  const SizedBox(height: 2),
                  Text(
                    '${headline.source} · ${relativeTimeLabel(headline.at)}',
                    style: context.text.bodySmall?.copyWith(color: tokens.textSecondary),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Icon(Icons.open_in_new, size: 14, color: tokens.textSecondary),
          ],
        ),
      ),
    );
  }

  Future<void> _open(BuildContext context) async {
    final uri = Uri.tryParse(headline.url);
    // Headline URLs come from a third-party feed: open web links only.
    if (uri == null || !isWebNewsLink(headline.url)) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched) {
      messenger?.showSnackBar(const SnackBar(content: Text('Could not open the article link.')));
    }
  }
}

/// `HH:mm` in device-local time -- see the panel's [FeatureInfoIcon] for
/// the explicit "times are shown in your device's local time zone"
/// disclosure this format depends on.
String _timeLabel(DateTime at) {
  final local = at.toLocal();
  return '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
}

/// "in 5 min" / "in 2 h" for a future event, "now" once inside the minute,
/// falling back to the fired event's clock time -- a countdown past zero
/// reads as a bug, not as news.
String calendarTimeLabel(CalendarEvent event) {
  if (event.hasFired) return _timeLabel(event.at);
  final remaining = event.at.difference(DateTime.now());
  if (remaining.inMinutes <= 0) return 'now';
  if (remaining.inMinutes < 60) return 'in ${remaining.inMinutes} min';
  if (remaining.inHours < 24) return 'in ${remaining.inHours} h';
  return _timeLabel(event.at);
}

/// "3 min ago" / "2 h ago" / "5 d ago" -- same relative-age convention as
/// `structure_map_screen.dart`'s `_freshnessLine`. Also backs the panel's
/// and the full screen's "Last updated ..." staleness caption.
String relativeTimeLabel(DateTime at) {
  final age = DateTime.now().difference(at);
  if (age.inMinutes < 1) return 'just now';
  if (age.inMinutes < 60) return '${age.inMinutes} min ago';
  if (age.inHours < 24) return '${age.inHours} h ago';
  return '${age.inDays} d ago';
}

/// Whether a feed-supplied headline URL is a plain web link (http or https).
bool isWebNewsLink(String url) {
  final uri = Uri.tryParse(url.trim());
  return uri != null && (uri.scheme == 'http' || uri.scheme == 'https') && uri.host.isNotEmpty;
}
