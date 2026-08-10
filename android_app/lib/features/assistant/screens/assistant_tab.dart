import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/theme_context.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../state/assistant_answers.dart';

/// The Assistant tab: tap a question, get an answer composed from what the
/// app already knows.
///
/// **It is not a model.** Every answer comes from [AssistantAnswers], a set of
/// pure functions over the live [DashboardState] -- no LLM, no network call,
/// no new secret or endpoint, nothing that could invent a figure. The copy on
/// screen says as much rather than implying otherwise, because a trader who
/// thinks they are talking to something clever will over-trust it.
///
/// It is also strictly read-only: it holds no controller and can send no
/// command. That is the same posture SmartAnalysisPanel already takes.
class AssistantTab extends ConsumerStatefulWidget {
  const AssistantTab({super.key});

  @override
  ConsumerState<AssistantTab> createState() => _AssistantTabState();
}

class _AssistantTabState extends ConsumerState<AssistantTab> {
  /// Newest last, so the column reads like a conversation.
  final _asked = <AssistantQuery>[];

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final state = ref.watch(dashboardProvider);

    return SafeArea(
      child: Column(
        children: [
          Expanded(
            child: ListView(
              padding: AppSpacing.pagePadding,
              children: [
                _Preamble(),
                AppSpacing.gapLg,
                for (final query in _asked) ...[
                  _QuestionBubble(label: query.label),
                  AppSpacing.gapSm,
                  _AnswerCard(answer: AssistantAnswers.answer(query, state)),
                  AppSpacing.gapLg,
                ],
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.md, AppSpacing.lg, AppSpacing.lg),
            decoration: BoxDecoration(
              color: tokens.background,
              border: Border(top: BorderSide(color: tokens.border)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('ASK', style: context.text.labelSmall),
                AppSpacing.gapSm,
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.sm,
                  children: [
                    for (final query in AssistantQuery.values)
                      ActionChip(
                        label: Text(query.label),
                        onPressed: () => setState(() {
                          // Re-asking moves the question to the bottom rather
                          // than stacking a duplicate: the answer is derived
                          // live, so two copies would always agree and only
                          // cost scroll.
                          _asked
                            ..remove(query)
                            ..add(query);
                        }),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Preamble extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Container(
      padding: AppSpacing.cardPadding,
      decoration: BoxDecoration(
        color: tokens.fillOf(tokens.brand),
        border: Border.all(color: tokens.strokeOf(tokens.brand)),
        borderRadius: AppRadius.cardShape,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.auto_awesome, size: 18, color: tokens.brand),
              const SizedBox(width: AppSpacing.sm),
              Text(
                'Reads your account, nothing else',
                style: context.text.titleSmall?.copyWith(color: tokens.brand),
              ),
            ],
          ),
          AppSpacing.gapSm,
          Text(
            'Answers are worked out on this phone from the readings your EA and bridge '
            'already send. Nothing is sent anywhere, and nothing here can place, change '
            'or close a trade.',
            style: context.text.bodySmall,
          ),
        ],
      ),
    );
  }
}

class _QuestionBubble extends StatelessWidget {
  const _QuestionBubble({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Align(
      alignment: Alignment.centerRight,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md, vertical: AppSpacing.sm),
        decoration: BoxDecoration(
          color: tokens.surfaceRaised,
          border: Border.all(color: tokens.border),
          borderRadius: AppRadius.cardShape,
        ),
        child: Text(label, style: context.text.bodyMedium),
      ),
    );
  }
}

class _AnswerCard extends StatelessWidget {
  const _AnswerCard({required this.answer});

  final AssistantAnswer answer;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final accent = switch (answer.tone) {
      AnswerTone.positive => tokens.positive,
      AnswerTone.negative => tokens.negative,
      AnswerTone.caution => tokens.brand,
      AnswerTone.neutral => tokens.textSecondary,
    };

    return Container(
      padding: AppSpacing.cardPadding,
      decoration: BoxDecoration(
        color: tokens.surface,
        border: Border.all(color: tokens.border),
        borderRadius: AppRadius.cardShape,
        boxShadow: tokens.cardShadow,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // A severity stripe rather than a coloured card: the answer text
          // stays at full contrast either way, and tone reads at a glance.
          Container(
            width: 3,
            height: 36,
            margin: const EdgeInsets.only(right: AppSpacing.md, top: 2),
            decoration: BoxDecoration(color: accent, borderRadius: BorderRadius.circular(2)),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(answer.text, style: context.text.bodyMedium),
                if (answer.detail != null) ...[
                  AppSpacing.gapXs,
                  Text(answer.detail!, style: context.text.bodySmall),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
