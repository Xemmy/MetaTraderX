import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/settings/app_lock_providers.dart';
import '../screens/lock_screen.dart';

/// Covers the WHOLE navigator while App Lock is locked (or still loading).
///
/// Installed through `MaterialApp.builder`, so it sits above every route,
/// dialog and bottom sheet. The lock used to be a branch inside the home
/// route only: Settings, the chart order builder, the Assistant and any open
/// dialog are separate routes pushed on top of home, so after background and
/// resume they stayed on screen and usable with the lock "on".
///
/// The covered navigator is kept mounted (route state survives the lock) but
/// [Offstage]: not painted, not hit-testable and out of the semantics tree,
/// and [ExcludeFocus] so the keyboard cannot type into a field behind it.
class AppLockGate extends ConsumerStatefulWidget {
  const AppLockGate({super.key, required this.child});

  /// The app's Navigator, as passed to `MaterialApp.builder`.
  final Widget child;

  @override
  ConsumerState<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends ConsumerState<AppLockGate> {
  @override
  Widget build(BuildContext context) {
    final lock = ref.watch(appLockProvider);
    final covered = !lock.loaded || (lock.enabled && lock.locked);

    ref.listen(appLockProvider, (previous, next) {
      final wasCovered = previous == null || !previous.loaded || (previous.enabled && previous.locked);
      final nowCovered = !next.loaded || (next.enabled && next.locked);
      if (nowCovered && !wasCovered) {
        // Drop the keyboard and any focused field behind the lock.
        FocusManager.instance.primaryFocus?.unfocus();
      }
    });

    return Stack(
      fit: StackFit.expand,
      children: [
        Offstage(
          key: const ValueKey('app-lock-covered-content'),
          offstage: covered,
          child: ExcludeFocus(excluding: covered, child: widget.child),
        ),
        if (covered)
          // LockScreen has a PIN TextField, which needs an Overlay ancestor;
          // the app's own Overlay lives inside the covered Navigator.
          Overlay(
            key: const ValueKey('app-lock-overlay'),
            // initialEntries is read once, when the Overlay is first built:
            // the entry must watch the lock state itself, or it keeps
            // showing whatever was true then (the loading spinner).
            initialEntries: [OverlayEntry(builder: (_) => const _LockCover())],
          ),
      ],
    );
  }
}

class _LockCover extends ConsumerWidget {
  const _LockCover();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ref.watch(appLockProvider.select((s) => s.loaded)) ? const LockScreen() : const _LockLoading();
  }
}

class _LockLoading extends StatelessWidget {
  const _LockLoading();

  @override
  Widget build(BuildContext context) {
    return const Scaffold(body: Center(child: CircularProgressIndicator()));
  }
}
