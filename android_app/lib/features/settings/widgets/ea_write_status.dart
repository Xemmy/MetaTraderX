import 'package:flutter/material.dart';

/// Shown under a settings card while its SET_EA_CONFIG write waits for the
/// EA's confirming EA_CONFIG: a spinner with "Applying…", or, once the wait
/// times out, [timedOutMessage].
class EaApplyingRow extends StatelessWidget {
  const EaApplyingRow({
    super.key,
    required this.timedOut,
    this.timedOutMessage = 'The EA has not confirmed. The values above are the last it reported.',
  });

  final bool timedOut;
  final String timedOutMessage;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            timedOut ? timedOutMessage : 'Applying…',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
      ],
    );
  }
}

/// The "N change(s) pending" bar under a settings card's drafted edits.
/// Discard drops the drafts; Apply starts the card's own confirm-and-send.
class PendingChangesBar extends StatelessWidget {
  const PendingChangesBar({
    super.key,
    required this.count,
    required this.onDiscard,
    required this.onApply,
    this.applyKey,
  });

  final int count;
  final VoidCallback onDiscard;
  final VoidCallback onApply;

  /// Key for the Apply button, which widget tests tap by key.
  final Key? applyKey;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            '$count change${count == 1 ? '' : 's'} pending',
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
          ),
        ),
        TextButton(onPressed: onDiscard, child: const Text('Discard')),
        const SizedBox(width: 4),
        FilledButton(key: applyKey, onPressed: onApply, child: const Text('Apply')),
      ],
    );
  }
}
