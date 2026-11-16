import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/trading_plan.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/format_money.dart';
import '../../../widgets/notice_banner.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../state/trading_plan_provider.dart';

/// "HH:mm" today, otherwise "Mon HH:mm" -- when a lock or a waiting change
/// ends, in the phone's own time.
String planTimeLabel(DateTime at, {DateTime? now}) {
  final local = at.toLocal();
  final today = (now ?? DateTime.now()).toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  final time = '${two(local.hour)}:${two(local.minute)}';
  final sameDay = local.year == today.year && local.month == today.month && local.day == today.day;
  if (sameDay) return time;
  const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  return '${days[local.weekday - 1]} $time';
}

/// One line saying how much room the plan leaves today: "Room today 142.00
/// of 200.00 · 3 of 5 entries left". Empty when no rule has a figure to show.
String planRoomText(PlanRoom room, String? currency) {
  final parts = <String>[
    if (room.dailyRoomMoney != null && room.dailyLimitMoney != null)
      'Room today ${formatMoney(room.dailyRoomMoney!, currency)} of ${formatMoney(room.dailyLimitMoney!, currency)}',
    if (room.entriesLeft != null && room.entriesMax != null) '${room.entriesLeft} of ${room.entriesMax} ${room.entriesMax == 1 ? 'entry' : 'entries'} left',
  ];
  return parts.join(' · ');
}

/// Where the selected account stands against its trading plan, shown where
/// an order is about to be placed so a limit is seen before the tap, not in
/// a refusal after it.
///
/// Renders nothing when the account has no plan or the plan has no rules.
/// When the plan is refusing entries it says why and until when; otherwise
/// it shows the room left, in a caution colour once that room is nearly gone.
class PlanStatusStrip extends ConsumerWidget {
  const PlanStatusStrip({super.key, this.margin = EdgeInsets.zero});

  final EdgeInsetsGeometry margin;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final plan = ref.watch(selectedTradingPlanProvider);
    if (plan == null || !plan.hasRules) return const SizedBox.shrink();

    final now = DateTime.now();
    final lock = plan.lockAt(now);
    if (lock != null) {
      final until = lock.until;
      return NoticeBanner(
        headline: until == null ? lock.title : '${lock.title} · until ${planTimeLabel(until, now: now)}',
        detail: 'Your plan is refusing new entries. Closing and protecting positions still works.',
        severity: NoticeSeverity.danger,
        margin: margin,
      );
    }

    final equity = ref.watch(dashboardProvider.select((s) => s.equity));
    final currency = ref.watch(dashboardProvider.select((s) => s.currency));
    final room = PlanRoom.of(plan, equity);
    final text = planRoomText(room, currency);
    if (text.isEmpty) return const SizedBox.shrink();

    if (room.nearLimit) {
      return NoticeBanner(headline: text, detail: 'Close to a limit in your plan.', severity: NoticeSeverity.caution, margin: margin);
    }
    final theme = Theme.of(context);
    return Padding(
      padding: margin,
      child: Row(
        children: [
          Icon(Icons.rule, size: 16, color: context.tokens.textSecondary),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(text, style: theme.textTheme.bodySmall?.copyWith(color: context.tokens.textSecondary)),
          ),
        ],
      ),
    );
  }
}
