import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/theme_context.dart';
import '../../../widgets/exp/exp_tab_headers.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../../dashboard/state/dashboard_notifier.dart';
import '../state/assistant_quick_questions.dart';
import '../state/assistant_turn.dart';

/// The Assistant tab: ask a free-text question, get an answer from a real
/// LLM the bridge calls server-side.
///
/// **A real model now answers, but the trust boundary is still explicit on
/// screen.** Earlier versions of this tab answered five fixed questions
/// entirely on-device, no network call. That's gone: every question --
/// canned or free-form -- now goes to Q_ASSISTANT, and the bridge relays it
/// to whichever LLM provider its operator configured
/// (vps_bridge/src/assistant/). [_Preamble] says so plainly, because a
/// trader who thinks nothing left the device would be wrong.
///
/// What hasn't changed: it is still strictly **read-only**. This screen
/// holds no trading command and can send none -- the wire protocol itself
/// has no path from an assistant answer to an order (see
/// vps_bridge/src/assistant/llmProvider.ts's `LlmProvider` interface, which
/// exposes nothing but a text completion). Same posture SmartAnalysisPanel
/// already takes.
class AssistantTab extends ConsumerStatefulWidget {
  const AssistantTab({super.key});

  @override
  ConsumerState<AssistantTab> createState() => _AssistantTabState();
}

class _AssistantTabState extends ConsumerState<AssistantTab> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _send(DashboardNotifier notifier, bool responding) {
    if (responding) return; // Buffered (v1): at most one question in flight.
    final question = _controller.text.trim();
    if (question.isEmpty) return;
    notifier.askAssistant(question);
    _controller.clear();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final state = ref.watch(dashboardProvider);
    final notifier = ref.read(dashboardProvider.notifier);
    final conversation = state.assistantConversation;
    final responding = state.isAssistantResponding;

    return SafeArea(
      child: Column(
        children: [
          Expanded(
            child: ListView(
              padding: AppSpacing.pagePadding,
              children: [
                const ExpTabHeader(ExpTab.assistant, padding: EdgeInsets.only(bottom: AppSpacing.lg)),
                const _Preamble(),
                AppSpacing.gapLg,
                for (final turn in conversation) ...[
                  _QuestionBubble(label: turn.question),
                  AppSpacing.gapSm,
                  _AnswerCard(turn: turn),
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
                // Quick-fill starters, not direct answer triggers -- tapping
                // one just puts its text in the box below, same as typing
                // it, so every question (canned or free-form) takes the
                // identical path to the assistant.
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.sm,
                  children: [
                    for (final query in AssistantQuery.values)
                      ActionChip(
                        label: Text(query.label),
                        onPressed: () => setState(() {
                          _controller
                            ..text = query.label
                            ..selection = TextSelection.collapsed(offset: query.label.length);
                        }),
                      ),
                  ],
                ),
                AppSpacing.gapSm,
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('assistant-question-field'),
                        controller: _controller,
                        enabled: !responding,
                        minLines: 1,
                        maxLines: 4,
                        textInputAction: TextInputAction.send,
                        onSubmitted: (_) => _send(notifier, responding),
                        decoration: const InputDecoration(
                          hintText: 'Ask about this account…',
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    IconButton(
                      key: const ValueKey('assistant-send-button'),
                      tooltip: 'Ask',
                      onPressed: responding ? null : () => _send(notifier, responding),
                      icon: responding
                          ? SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2, color: tokens.textSecondary),
                            )
                          : const Icon(Icons.send),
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
  const _Preamble();

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Container(
      padding: AppSpacing.cardPadding,
      decoration: BoxDecoration(
        color: tokens.fillOf(tokens.brand),
        border: Border.all(color: tokens.strokeOf(tokens.brand)),
        borderRadius: context.shape.cardRadius,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.auto_awesome, size: 18, color: tokens.brand),
              const SizedBox(width: AppSpacing.sm),
              Text('Reads your account, never trades', style: context.text.titleSmall?.copyWith(color: tokens.brand)),
            ],
          ),
          AppSpacing.gapSm,
          Text(
            'Your question and a summary of this account (balance, positions, exposure, '
            'drawdown -- never a password or access key) are sent to the AI provider your '
            'bridge is configured to use, to generate an answer. Nothing here can place, '
            'change, or close a trade.',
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
          borderRadius: context.shape.cardRadius,
        ),
        child: Text(label, style: context.text.bodyMedium),
      ),
    );
  }
}

class _AnswerCard extends StatelessWidget {
  const _AnswerCard({required this.turn});

  final AssistantTurn turn;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;

    if (turn.isPending) {
      return Container(
        padding: AppSpacing.cardPadding,
        decoration: BoxDecoration(
          color: tokens.surface,
          border: Border.all(color: tokens.border),
          borderRadius: context.shape.cardRadius,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: tokens.textSecondary)),
            const SizedBox(width: AppSpacing.sm),
            Text('Thinking…', style: context.text.bodySmall),
          ],
        ),
      );
    }

    final isError = turn.error != null;
    final accent = isError ? tokens.negative : tokens.textSecondary;

    return Container(
      padding: AppSpacing.cardPadding,
      decoration: BoxDecoration(
        color: tokens.surface,
        border: Border.all(color: tokens.border),
        borderRadius: context.shape.cardRadius,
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
            child: Text(isError ? turn.error! : turn.answer!, style: context.text.bodyMedium),
          ),
        ],
      ),
    );
  }
}
