import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/theme_context.dart';
import '../../dashboard/providers/dashboard_providers.dart';
import '../../dashboard/state/dashboard_notifier.dart';
import '../../../core/settings/feature_flags_providers.dart';
import '../state/assistant_quick_questions.dart';
import '../state/assistant_tool_labels.dart';
import '../state/assistant_turn.dart';
import '../widgets/assistant_proposal_card.dart';

/// The Assistant screen: ask a free-text question, get an answer from a real
/// LLM the bridge calls server-side.
///
/// **A real model now answers, but the trust boundary is still explicit on
/// screen.** Earlier versions of this tab answered five fixed questions
/// entirely on-device, no network call. That's gone: every question --
/// canned or free-form -- now goes to Q_ASSISTANT, and the bridge relays it
/// to whichever LLM provider its operator configured
/// (vps_bridge/src/assistant/). [showAssistantPrivacySheet] (the (i) button) says so plainly, because a
/// trader who thinks nothing left the device would be wrong.
///
/// What hasn't changed: it is still strictly **read-only**. This screen
/// holds no trading command and can send none -- the wire protocol itself
/// has no path from an assistant answer to an order. The model can look up
/// more of the account's data on the bridge (trade history, market
/// structure, news -- vps_bridge/src/assistant/tools.ts), but only through
/// read-only lookups; the answer says which ("Looked at: ..."). Same posture
/// SmartAnalysisPanel already takes.
/// The Assistant as a pushed route, opened from the floating "Ask AI" chip
/// on the main screen. Wraps [AssistantTab] with a back button and the (i)
/// privacy button.
class AssistantPage extends StatelessWidget {
  const AssistantPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Assistant'),
        actions: [
          IconButton(
            key: const ValueKey('assistant-info-button'),
            tooltip: 'What is shared',
            icon: const Icon(Icons.info_outline),
            onPressed: () => showAssistantPrivacySheet(context),
          ),
        ],
      ),
      body: const AssistantTab(),
    );
  }
}

/// What leaves the device, stated plainly. Same text the always-visible card
/// used to carry; moved behind an (i) so it stops crowding the chat.
Future<void> showAssistantPrivacySheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    // Keeps the sheet clear of the Android gesture/navigation bar, which
    // otherwise covered its last line.
    useSafeArea: true,
    builder: (_) => const SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(AppSpacing.xl, 0, AppSpacing.xl, AppSpacing.xl),
        child: _PrivacyNote(),
      ),
    ),
  );
}

class AssistantTab extends ConsumerStatefulWidget {
  const AssistantTab({super.key});

  @override
  ConsumerState<AssistantTab> createState() => _AssistantTabState();
}

class _AssistantTabState extends ConsumerState<AssistantTab> {
  final _controller = TextEditingController();
  final _scroll = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _send(DashboardNotifier notifier, bool responding) {
    if (responding) return; // Buffered (v1): at most one question in flight.
    final question = _controller.text.trim();
    if (question.isEmpty) return;
    _ask(notifier, question);
    _controller.clear();
  }

  void _ask(DashboardNotifier notifier, String question) {
    final flags = ref.read(featureFlagsProvider);
    notifier.askAssistant(question, proposalsEnabled: flags.showAssistant && flags.assistantSettingsChanges);
    _scrollToEnd();
  }

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    });
  }

  void _prefill(String text) {
    setState(() {
      _controller
        ..text = text
        ..selection = TextSelection.collapsed(offset: text.length);
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final state = ref.watch(dashboardProvider);
    final flags = ref.watch(featureFlagsProvider);
    final notifier = ref.read(dashboardProvider.notifier);
    final conversation = state.assistantConversation;
    final responding = state.isAssistantResponding;

    // Follow the newest turn as answers arrive.
    ref.listen(dashboardProvider.select((s) => s.assistantConversation.length), (_, __) => _scrollToEnd());
    ref.listen(dashboardProvider.select((s) => s.isAssistantResponding), (_, __) => _scrollToEnd());

    return SafeArea(
      child: Column(
        children: [
          Expanded(
            child: conversation.isEmpty
                ? _EmptyState(onPick: _prefill, settingsChanges: flags.showAssistant && flags.assistantSettingsChanges)
                : ListView.separated(
                    controller: _scroll,
                    padding: const EdgeInsets.all(AppSpacing.lg),
                    itemCount: conversation.length,
                    separatorBuilder: (_, __) => AppSpacing.gapLg,
                    itemBuilder: (context, i) {
                      final turn = conversation[i];
                      final isLast = i == conversation.length - 1;
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _QuestionBubble(label: turn.question),
                          AppSpacing.gapSm,
                          _AnswerBubble(
                            turn: turn,
                            onRetry: isLast && turn.error != null && !responding
                                ? () => _ask(notifier, turn.question)
                                : null,
                          ),
                          for (final proposal in turn.proposals) AssistantProposalCard(proposal: proposal),
                        ],
                      );
                    },
                  ),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(AppSpacing.lg, AppSpacing.sm, AppSpacing.lg, AppSpacing.md),
            decoration: BoxDecoration(
              color: tokens.background,
              border: Border(top: BorderSide(color: tokens.border)),
            ),
            child: Row(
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
                    decoration: InputDecoration(
                      hintText: 'Ask about this account…',
                      isDense: true,
                      filled: true,
                      fillColor: tokens.surface,
                      contentPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg, vertical: AppSpacing.md),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(AppRadius.pill),
                        borderSide: BorderSide(color: tokens.border),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(AppRadius.pill),
                        borderSide: BorderSide(color: tokens.border),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                IconButton.filled(
                  key: const ValueKey('assistant-send-button'),
                  tooltip: 'Ask',
                  onPressed: responding ? null : () => _send(notifier, responding),
                  icon: responding
                      ? SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2, color: tokens.textSecondary),
                        )
                      : const Icon(Icons.arrow_upward),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Shown until the first question: a short prompt and four starter cards.
/// Starters only fill the question box, same as typing, so every question
/// takes the identical path to the assistant.
class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.onPick, this.settingsChanges = false});

  final ValueChanged<String> onPick;
  final bool settingsChanges;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(AppSpacing.md),
              decoration: BoxDecoration(shape: BoxShape.circle, color: tokens.fillOf(tokens.brand)),
              child: Icon(Icons.auto_awesome, size: 28, color: tokens.brand),
            ),
            AppSpacing.gapMd,
            Text('Ask about your account', style: context.text.titleMedium),
            const SizedBox(height: AppSpacing.xs),
            Text(
              settingsChanges ? 'Reads your account. Suggests settings changes you approve; never trades.' : 'Reads your account, never trades.',
              style: context.text.bodySmall?.copyWith(color: tokens.textSecondary),
            ),
            AppSpacing.gapLg,
            Wrap(
              alignment: WrapAlignment.center,
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: [
                for (final query in AssistantQuery.values.take(4))
                  SizedBox(
                    width: 156,
                    child: Material(
                      color: tokens.surface,
                      shape: RoundedRectangleBorder(
                        borderRadius: context.shape.cardRadius,
                        side: BorderSide(color: tokens.border),
                      ),
                      child: InkWell(
                        borderRadius: context.shape.cardRadius,
                        onTap: () => onPick(query.label),
                        child: Padding(
                          padding: const EdgeInsets.all(AppSpacing.md),
                          child: Text(query.label, style: context.text.bodySmall),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _PrivacyNote extends StatelessWidget {
  const _PrivacyNote();

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.auto_awesome, size: 20, color: tokens.brand),
            const SizedBox(width: AppSpacing.sm),
            Text('Reads your account, never trades', style: context.text.titleMedium?.copyWith(color: tokens.brand)),
          ],
        ),
        AppSpacing.gapMd,
        Text(
          'Your question, your last few answers, and a summary of this account (balance, '
          'positions, exposure, drawdown -- never a password or access key) are sent to the '
          'AI provider your bridge is configured to use, to generate an answer. To answer '
          'deeper questions it may also look up your trade history, open and pending '
          'orders, stop-losses, market readings and news on the bridge, and what it finds '
          'is sent to that provider too. Nothing here can place, change, or close a trade by itself. If you turn on '
          '"Let the assistant propose settings changes", it can suggest a change to an EA '
          'setting, but nothing changes until you tap Apply and confirm.',
          style: context.text.bodyMedium?.copyWith(height: 1.4),
        ),
      ],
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
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.8),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md, vertical: AppSpacing.sm),
          decoration: BoxDecoration(
            color: tokens.brand,
            borderRadius: context.shape.cardRadius,
          ),
          child: Text(label, style: context.text.bodyMedium?.copyWith(color: tokens.onBrand)),
        ),
      ),
    );
  }
}

class _AnswerBubble extends StatelessWidget {
  const _AnswerBubble({required this.turn, this.onRetry});

  final AssistantTurn turn;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final isError = turn.error != null;
    final accent = isError ? tokens.negative : tokens.brand;

    final Widget content;
    if (turn.isPending) {
      content = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: tokens.textSecondary)),
          const SizedBox(width: AppSpacing.sm),
          Text('Thinking…', style: context.text.bodySmall),
        ],
      );
    } else {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          SelectableText(
            isError ? turn.error! : turn.answer!,
            style: context.text.bodyMedium?.copyWith(height: 1.4),
          ),
          if (!isError && turn.toolsUsed.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.sm),
              child: Row(
                key: const ValueKey('assistant-tools-used'),
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.manage_search, size: 14, color: tokens.textSecondary),
                  const SizedBox(width: AppSpacing.xs),
                  Flexible(
                    child: Text(
                      'Looked at: ${assistantToolLabels(turn.toolsUsed).join(' · ')}',
                      style: context.text.bodySmall?.copyWith(color: tokens.textSecondary),
                    ),
                  ),
                ],
              ),
            ),
          // An answer worth keeping is one tap from the clipboard, rather
          // than a long-press-and-drag selection on a phone.
          if (!isError)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xs),
              child: TextButton.icon(
                key: const ValueKey('assistant-copy-button'),
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: turn.answer!));
                  if (!context.mounted) return;
                  ScaffoldMessenger.of(context)
                    ..hideCurrentSnackBar()
                    ..showSnackBar(const SnackBar(content: Text('Answer copied')));
                },
                icon: const Icon(Icons.copy_outlined, size: 16),
                label: const Text('Copy'),
                style: TextButton.styleFrom(
                  foregroundColor: tokens.textSecondary,
                  padding: EdgeInsets.zero,
                  minimumSize: const Size(0, 32),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
            ),
          if (onRetry != null)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.sm),
              child: TextButton.icon(
                key: const ValueKey('assistant-retry-button'),
                onPressed: onRetry,
                icon: const Icon(Icons.refresh, size: 16),
                label: const Text('Retry'),
                style: TextButton.styleFrom(
                  foregroundColor: accent,
                  padding: EdgeInsets.zero,
                  minimumSize: const Size(0, 32),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
            ),
        ],
      );
    }

    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.92),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 28,
              height: 28,
              margin: const EdgeInsets.only(right: AppSpacing.sm),
              decoration: BoxDecoration(shape: BoxShape.circle, color: tokens.fillOf(accent)),
              child: Icon(isError ? Icons.error_outline : Icons.auto_awesome, size: 16, color: accent),
            ),
            Flexible(
              child: Container(
                padding: const EdgeInsets.all(AppSpacing.md),
                decoration: BoxDecoration(
                  color: isError ? tokens.fillOf(tokens.negative) : tokens.surface,
                  border: Border.all(color: isError ? tokens.strokeOf(tokens.negative) : tokens.border),
                  borderRadius: context.shape.cardRadius,
                ),
                child: content,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
