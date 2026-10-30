import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/queued_command.dart';
import '../../../core/network/command_queue_service.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/wire_labels.dart';
import '../../../widgets/confirm_destructive_action.dart';
import '../../../widgets/status_pill.dart';
import '../providers/dashboard_providers.dart';

/// Short summary for the offline command queue's pill, or null when there is
/// nothing to show (empty queue). Needing the trader's attention (expired or
/// failed) outranks routine syncing.
String? commandQueueSummary(List<QueuedCommand> items) {
  if (items.isEmpty) return null;
  final stuck = items.where((c) => !c.isActive).length;
  if (stuck > 0) return '$stuck need${stuck == 1 ? 's' : ''} attention';
  final syncing = items.any((c) => c.state == QueuedCommandState.inFlight);
  return syncing ? 'Syncing ${items.length}' : '${items.length} queued';
}

/// Small pill beside the connection badge showing queued commands. Hidden
/// while the queue is empty. Tapping it opens [CommandQueueSheet].
class CommandQueueIndicator extends ConsumerWidget {
  const CommandQueueIndicator({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items = ref.watch(commandQueueItemsProvider).valueOrNull ?? const <QueuedCommand>[];
    final summary = commandQueueSummary(items);
    if (summary == null) return const SizedBox.shrink();
    final tokens = context.tokens;
    final needsAttention = items.any((c) => !c.isActive);
    return Semantics(
      button: true,
      label: 'Queued commands: $summary',
      child: InkWell(
        borderRadius: AppRadius.pillShape,
        onTap: () => showCommandQueueSheet(context),
        child: StatusPill(label: summary, accent: needsAttention ? tokens.negative : tokens.brand),
      ),
    );
  }
}

Future<void> showCommandQueueSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => const CommandQueueSheet(),
  );
}

/// Lists queued commands with manual controls: Sync now, Retry (an expired or
/// failed item, after confirmation), Discard, Clear all.
class CommandQueueSheet extends ConsumerWidget {
  const CommandQueueSheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final queue = ref.watch(commandQueueProvider);
    final items = ref.watch(commandQueueItemsProvider).valueOrNull ?? const <QueuedCommand>[];
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(AppSpacing.lg, 0, AppSpacing.lg, AppSpacing.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Queued commands', style: context.text.titleMedium),
            const SizedBox(height: AppSpacing.xs),
            Text(
              'Protective changes made while offline are held here and sent, in order, once the '
              'bridge is reachable. Each is executed at most once.',
              style: context.text.bodySmall,
            ),
            const SizedBox(height: AppSpacing.md),
            if (items.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: AppSpacing.lg),
                child: Center(child: Text('Nothing queued')),
              )
            else
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [for (final item in items) _QueuedCommandTile(item: item, queue: queue)],
                ),
              ),
            const SizedBox(height: AppSpacing.md),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: queue == null || items.isEmpty
                        ? null
                        : () async {
                            final confirmed = await confirmDestructiveAction(
                              context,
                              title: 'Clear all queued commands',
                              body: 'Drops ${items.length} queued command${items.length == 1 ? '' : 's'} without '
                                  'sending them. Anything already delivered stays applied.',
                              confirmLabel: 'Clear all',
                            );
                            if (confirmed) queue.clearAll();
                          },
                    child: const Text('Clear all'),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: FilledButton(
                    onPressed: queue == null ? null : queue.syncNow,
                    child: const Text('Sync now'),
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

class _QueuedCommandTile extends StatelessWidget {
  const _QueuedCommandTile({required this.item, required this.queue});

  final QueuedCommand item;
  final CommandQueueService? queue;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final (String stateLabel, Color accent) = switch (item.state) {
      QueuedCommandState.pending => ('Pending', tokens.brand),
      QueuedCommandState.inFlight => ('Sending', tokens.brand),
      QueuedCommandState.expired => ('Expired', tokens.negative),
      QueuedCommandState.failed => ('Failed', tokens.negative),
    };
    final age = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(item.createdAtMs));
    final details = [
      if (item.accountId != null) 'Account ${item.accountId}',
      _formatAge(age),
      if (item.attempts > 0) '${item.attempts} attempt${item.attempts == 1 ? '' : 's'}',
      if (item.lastError != null && !item.isActive) humanGuardMessage(item.lastError!, null),
    ].join(' · ');
    final queue = this.queue;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(humanCommandLabel(item.type)),
      subtitle: Text(details),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          StatusPill(label: stateLabel, accent: accent),
          if (queue != null && !item.isActive)
            IconButton(
              icon: const Icon(Icons.replay),
              tooltip: 'Retry',
              onPressed: () async {
                final confirmed = await confirmDestructiveAction(
                  context,
                  title: 'Send ${humanCommandLabel(item.type)} again',
                  body: 'This was queued ${_formatAge(age)}. Send it now only if it still matches what '
                      'you want on the account.',
                  confirmLabel: 'Send',
                  danger: false,
                );
                if (confirmed) queue.retry(item.msgId);
              },
            ),
          if (queue != null)
            IconButton(
              icon: const Icon(Icons.close),
              tooltip: 'Discard',
              onPressed: () => queue.discard(item.msgId),
            ),
        ],
      ),
    );
  }

  static String _formatAge(Duration age) {
    if (age.inMinutes < 1) return 'just now';
    if (age.inHours < 1) return '${age.inMinutes} min ago';
    return '${age.inHours} h ago';
  }
}
