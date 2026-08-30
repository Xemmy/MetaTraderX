import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/market/market_session.dart';
import '../../../core/market/session_clock.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/theme/theme_context.dart';
import '../../market/screens/market_sessions_screen.dart';

/// Dashboard entry point for the Market Sessions screen.
///
/// Shows the one line a trader glancing at the dashboard actually wants --
/// what is open, or what opens next and when -- and pushes the full screen
/// on tap. Same shape as `activity/widgets/structure_map_card.dart`.
class MarketSessionsCard extends StatefulWidget {
  const MarketSessionsCard({super.key});

  @override
  State<MarketSessionsCard> createState() => _MarketSessionsCardState();
}

class _MarketSessionsCardState extends State<MarketSessionsCard> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    // Once a minute is enough here: this line is rendered to the minute,
    // unlike the screen's own second-by-second countdown.
    _ticker = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final nowUtc = DateTime.now().toUtc();
    final subtitle = _subtitle(nowUtc);

    return Card(
      child: ListTile(
        leading: Icon(Icons.public_outlined, color: AppColors.categoryCyan),
        title: Text('Market Sessions', style: context.text.titleSmall),
        subtitle: Text(
          subtitle,
          style: context.text.bodySmall?.copyWith(
            color: tokens.textSecondary,
            fontFeatures: AppTypography.numericFeatures,
          ),
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const MarketSessionsScreen()),
        ),
      ),
    );
  }

  /// Priority order is deliberate: the overlap is the most tradeable fact
  /// on this screen, so it wins over a plain "open now" list when it is
  /// running.
  String _subtitle(DateTime nowUtc) {
    if (!isForexOpenAt(nowUtc)) {
      final reopen = nextForexOpenUtc(nowUtc);
      return 'Closed — reopens in ${formatCountdown(reopen.difference(nowUtc))}';
    }

    final overlap = overlapForLocalDay(nowUtc);
    if (overlap != null && overlap.contains(nowUtc)) {
      return 'London–New York overlap · '
          '${formatCountdown(overlap.endUtc.difference(nowUtc))} left';
    }

    final open = windowsForLocalDay(nowUtc)
        .where((w) => w.isOpenAt(nowUtc))
        .map((w) => w.session.name)
        .toList();

    DateTime? soonest;
    MarketSession? soonestSession;
    for (final session in kMarketSessions) {
      final next = nextOpenUtc(session, nowUtc);
      if (next == null) continue;
      if (soonest == null || next.isBefore(soonest)) {
        soonest = next;
        soonestSession = session;
      }
    }

    final nextLabel = soonest == null || soonestSession == null
        ? null
        : '${soonestSession.name} in ${formatCountdown(soonest.difference(nowUtc))}';

    if (open.isEmpty) return nextLabel == null ? 'No session open' : 'Next: $nextLabel';
    final openLabel = '${open.join(', ')} open';
    return nextLabel == null ? openLabel : '$openLabel · next $nextLabel';
  }
}
