import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/settings/settings_providers.dart';
import 'core/theme/app_theme.dart';
import 'core/theme/theme_mode_providers.dart';
import 'features/main/screens/main_screen.dart';
import 'features/onboarding/screens/setup_screen.dart';

/// Both themes are built from `core/theme/`'s token layer rather than being
/// spelled out inline here. Light mode used to be a bare
/// `ColorScheme.fromSeed(seedColor: Colors.teal)` with nothing else set, which
/// is why it looked unfinished next to dark; both are now first-class.
///
/// A [ConsumerWidget] because the trader can now force Light or Dark from
/// Settings instead of only following the system -- see [themeModeProvider].
class MetaTraderXApp extends ConsumerWidget {
  const MetaTraderXApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return MaterialApp(
      title: 'MetaTraderX',
      debugShowCheckedModeBanner: false,
      themeMode: ref.watch(themeModeProvider),
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(),
      home: const _AppRoot(),
    );
  }
}

/// Routes between loading, first-run setup (no bridge settings saved yet),
/// and the dashboard, based on [settingsProvider].
class _AppRoot extends ConsumerWidget {
  const _AppRoot();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settingsAsync = ref.watch(settingsProvider);
    return settingsAsync.when(
      loading: () => const _LoadingScreen(),
      error: (_, _) => const _LoadingScreen(),
      data: (settings) => settings == null ? const SetupScreen() : const MainScreen(),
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
