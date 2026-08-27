import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/settings/app_lock_providers.dart';
import '../../lock/widgets/pin_dialogs.dart';

/// App Lock's Settings section: enable/disable, biometrics toggle, change
/// PIN. Mirrors `_ThemeModeTile`'s weight and placement in settings_tab.dart
/// -- a self-contained widget, not the EA Tuning section's draft/apply
/// machinery, since there is nothing remote to synchronise here.
class AppLockSection extends ConsumerWidget {
  const AppLockSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(appLockProvider);
    final notifier = ref.read(appLockProvider.notifier);
    final theme = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: () => _toggleEnabled(context, ref, state),
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('App Lock', style: theme.textTheme.bodyLarge),
                        Text(
                          'Require a PIN or biometrics to open the app, or after it has been backgrounded.',
                          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  CupertinoSwitch(value: state.enabled, onChanged: (_) => _toggleEnabled(context, ref, state)),
                ],
              ),
            ),
          ),
          if (state.enabled) ...[
            FutureBuilder<bool>(
              future: ref.read(appLockServiceProvider).canUseBiometrics(),
              builder: (context, snapshot) {
                if (snapshot.data != true) return const SizedBox.shrink();
                return InkWell(
                  onTap: () => notifier.setUseBiometrics(!state.useBiometrics),
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Row(
                      children: [
                        Expanded(child: Text('Use biometrics', style: theme.textTheme.bodyMedium)),
                        CupertinoSwitch(
                          value: state.useBiometrics,
                          onChanged: (value) => notifier.setUseBiometrics(value),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                icon: const Icon(Icons.password, size: 18),
                label: const Text('Change PIN'),
                onPressed: () => _changePin(context),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _toggleEnabled(BuildContext context, WidgetRef ref, AppLockState state) async {
    if (state.enabled) {
      // Turning the lock off is gated behind re-entering the PIN -- someone
      // who picks up an unlocked phone mid-session should not be able to
      // permanently disable App Lock without knowing it.
      final verified = await showVerifyPinDialog(
        context,
        title: 'Turn off App Lock?',
        body: 'Enter your PIN to turn off App Lock.',
      );
      if (verified) await ref.read(appLockProvider.notifier).disable();
    } else {
      await showSetPinDialog(context);
    }
  }

  Future<void> _changePin(BuildContext context) async {
    final verified = await showVerifyPinDialog(
      context,
      title: 'Change PIN',
      body: 'Enter your current PIN to continue.',
    );
    if (verified && context.mounted) await showSetPinDialog(context);
  }
}
