import 'package:flutter/material.dart';

import '../../../core/network/connection_status.dart';

/// One line of the "nothing connected yet" checklist.
class FirstRunStep {
  const FirstRunStep(this.label, {required this.done});

  final String label;
  final bool done;
}

/// The steps shown while no account has reported yet, from what the app
/// actually knows. It never claims more than the connection status proves:
/// "bridge reached" is true only while connected, and the account step stays
/// open until an account arrives (this checklist is replaced by the real
/// Dashboard at that point).
List<FirstRunStep> firstRunSteps(WebSocketConnectionStatus status) {
  final connected = status == WebSocketConnectionStatus.connected;
  return [
    FirstRunStep('Reach your bridge', done: connected),
    const FirstRunStep('Wait for your MT5 terminal to report its account', done: false),
  ];
}

/// Shown on the Dashboard in place of a screen of dashes. [waiting] is the
/// original one-line message, kept so it stays the anchor for tests.
class FirstRunChecklist extends StatelessWidget {
  const FirstRunChecklist({super.key, required this.status, required this.waiting});

  final WebSocketConnectionStatus status;
  final Widget waiting;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        waiting,
        const SizedBox(height: 12),
        for (final step in firstRunSteps(status))
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                Icon(
                  step.done ? Icons.check_circle : Icons.radio_button_unchecked,
                  size: 20,
                  color: step.done ? scheme.primary : scheme.outline,
                ),
                const SizedBox(width: 8),
                Expanded(child: Text(step.label)),
              ],
            ),
          ),
        const SizedBox(height: 8),
        Text(
          'No terminal yet? Add one below, or check the connection from Settings > Bridge connection > Check connection.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }
}
