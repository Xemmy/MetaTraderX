import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/settings/app_lock_providers.dart';
import 'core/settings/feature_flags_providers.dart';
import 'core/demo/demo_mode.dart';
import 'core/settings/settings_providers.dart';
import 'core/theme/app_spacing.dart';
import 'core/theme/app_theme.dart';
import 'core/theme/design_providers.dart';
import 'core/theme/theme_mode_providers.dart';
import 'features/lock/widgets/app_lock_gate.dart';
import 'features/main/screens/main_screen.dart';
import 'features/onboarding/screens/setup_screen.dart';

/// Both themes are built from `core/theme/`'s token layer rather than being
/// spelled out inline here. Light mode used to be a bare
/// `ColorScheme.fromSeed` off a single teal seed with nothing else set, which
/// is why it looked unfinished next to dark; both are now first-class.
///
/// A [ConsumerWidget] because the trader can now force Light or Dark from
/// Settings instead of only following the system -- see [themeModeProvider].
class MetaTraderXApp extends ConsumerWidget {
  const MetaTraderXApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final design = ref.watch(designProvider);
    final experimental = ref.watch(featureFlagsProvider.select((f) => f.useExperimentalDesign));
    return MaterialApp(
      title: 'MetaTraderX',
      debugShowCheckedModeBanner: false,
      themeMode: ref.watch(themeModeProvider),
      theme: AppTheme.light(design, experimental),
      darkTheme: AppTheme.dark(design, experimental),
      // The light <-> dark (and design-to-design) blend runs on the app's own
      // motion token rather than Flutter's default linear 200ms.
      themeAnimationDuration: AppMotion.themeSwitch,
      themeAnimationCurve: Curves.easeInOut,
      // App Lock covers the whole Navigator -- every pushed route, dialog
      // and sheet -- not just the home route (see AppLockGate).
      builder: (context, child) => AppLockGate(child: child ?? const SizedBox.shrink()),
      home: const _AppRoot(),
    );
  }
}

/// Routes between loading, the App Lock gate, first-run setup (no bridge
/// settings saved yet), and the dashboard.
///
/// A [ConsumerStatefulWidget] (not stateless, unlike before App Lock
/// existed) so it can register a [WidgetsBindingObserver] -- the same idiom
/// `main_screen.dart`'s own observer already uses for the background
/// keep-alive service, kept here rather than there because App Lock has to
/// gate [SetupScreen] and the loading state too, not just [MainScreen].
class _AppRoot extends ConsumerStatefulWidget {
  const _AppRoot();

  @override
  ConsumerState<_AppRoot> createState() => _AppRootState();
}

class _AppRootState extends ConsumerState<_AppRoot> with WidgetsBindingObserver {
  /// False until the lock has been passed once in this process. Before that
  /// nothing is built behind the lock (same as before AppLockGate existed:
  /// no connection is opened until the trader unlocks). After it, a re-lock
  /// on resume keeps the screens mounted under the gate.
  bool _passedLockOnce = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // `paused` only, matching main_screen.dart's own observer -- not
    // `inactive`, which fires on transient interruptions (the app switcher
    // preview, an incoming call, a system dialog) and would make the lock
    // feel trigger-happy for something the trader didn't actually leave.
    if (state == AppLifecycleState.paused) {
      ref.read(appLockProvider.notifier).lock();
    }
  }

  @override
  Widget build(BuildContext context) {
    final lockState = ref.watch(appLockProvider);
    if (!lockState.loaded) return const _LoadingScreen();
    // AppLockGate (MaterialApp.builder) draws the lock screen itself.
    if (lockState.enabled && lockState.locked && !_passedLockOnce) return const _LoadingScreen();
    _passedLockOnce = true;

    final settingsAsync = ref.watch(settingsProvider);
    return settingsAsync.when(
      loading: () => const _LoadingScreen(),
      error: (_, _) => const _LoadingScreen(),
      data: (settings) => settings == null && !ref.watch(demoModeProvider) ? const SetupScreen() : const MainScreen(),
    );
  }
}

class _LoadingScreen extends StatelessWidget {
  const _LoadingScreen();

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      body: Center(child: CircularProgressIndicator()),
    );
  }
}
