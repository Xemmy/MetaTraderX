import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/settings/settings_providers.dart';
import 'features/main/screens/main_screen.dart';
import 'features/onboarding/screens/setup_screen.dart';

class MetaTraderXApp extends StatelessWidget {
  const MetaTraderXApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'MetaTraderX',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.system,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.teal),
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.teal, brightness: Brightness.dark),
        scaffoldBackgroundColor: const Color(0xFF14171D),
        cardTheme: const CardThemeData(color: Color(0xFF1E222D)),
        textTheme: ThemeData(brightness: Brightness.dark).textTheme.apply(
              bodyColor: const Color(0xFFE1E1E1),
              displayColor: const Color(0xFFE1E1E1),
            ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: const Color(0xFF14171D),
          labelStyle: const TextStyle(color: Color(0xFFA0A0A0)),
          hintStyle: const TextStyle(color: Color(0xFFA0A0A0)),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: const BorderSide(color: Color(0xFF3A3F4B)),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: const BorderSide(color: Color(0xFF3A3F4B)),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: BorderSide(color: Colors.teal.shade300, width: 1.5),
          ),
        ),
      ),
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
