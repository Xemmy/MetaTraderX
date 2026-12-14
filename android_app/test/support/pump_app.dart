import 'package:android_app/app.dart';
import 'package:android_app/core/network/websocket_service.dart';
import 'package:android_app/core/settings/bridge_settings.dart';
import 'package:android_app/core/settings/settings_providers.dart';
import 'package:android_app/core/theme/app_design.dart';
import 'package:android_app/core/theme/app_theme.dart';
import 'package:android_app/core/theme/design_providers.dart';
import 'package:android_app/core/theme/theme_mode_providers.dart';
import 'package:android_app/core/theme/theme_mode_repository.dart';
import 'package:android_app/features/dashboard/providers/dashboard_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Shared harness for widget tests that should see the app as a trader does:
/// the real [AppTheme] for a chosen design and brightness, a phone-sized
/// surface and an optional text scale. Most older tests pump an un-themed
/// MaterialApp, which hides contrast, shape and overflow problems.

/// Every look the app ships: each design in light and dark.
final List<({AppDesign design, Brightness brightness})> kAllLooks = [
  for (final design in AppDesign.values)
    for (final brightness in Brightness.values) (design: design, brightness: brightness),
];

/// A common Android phone in logical pixels.
const Size kPhoneSize = Size(412, 915);

class FixedDesignRepository extends DesignRepository {
  FixedDesignRepository(this.design);
  final AppDesign design;
  @override
  Future<AppDesign> load() async => design;
  @override
  Future<void> save(AppDesign design) async {}
}

class FixedThemeModeRepository extends ThemeModeRepository {
  FixedThemeModeRepository(this.mode);
  final ThemeMode mode;
  @override
  Future<ThemeMode> load() async => mode;
  @override
  Future<void> save(ThemeMode mode) async {}
}

void _sizeView(WidgetTester tester, Size size, double textScale) {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    tester.platformDispatcher.clearTextScaleFactorTestValue();
  });
}

/// Pumps [child] inside a themed MaterialApp + ProviderScope.
Future<void> pumpThemed(
  WidgetTester tester,
  Widget child, {
  AppDesign design = AppDesign.classic,
  Brightness brightness = Brightness.dark,
  double textScale = 1.0,
  Size size = kPhoneSize,
  List<Override> overrides = const [],
}) async {
  _sizeView(tester, size, textScale);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [webSocketServiceProvider.overrideWithValue(WebSocketService()), ...overrides],
      child: MaterialApp(
        theme: brightness == Brightness.dark ? AppTheme.dark(design) : AppTheme.light(design),
        home: Scaffold(body: child),
      ),
    ),
  );
}

/// Pumps the whole app shell (no bridge settings prompt, no socket) in one
/// look. Returns the container so a test can switch tabs or read state.
Future<ProviderContainer> pumpFullApp(
  WidgetTester tester, {
  AppDesign design = AppDesign.classic,
  Brightness brightness = Brightness.dark,
  double textScale = 1.0,
  Size size = kPhoneSize,
  List<Override> overrides = const [],
}) async {
  _sizeView(tester, size, textScale);
  final container = ProviderContainer(
    overrides: [
      settingsProvider.overrideWith(
        (ref) async => const BridgeSettings(
          wssUrl: 'wss://test.invalid:8443',
          hmacSecret: 'test-secret',
          allowInsecureCertificates: false,
        ),
      ),
      webSocketServiceProvider.overrideWithValue(WebSocketService()),
      designRepositoryProvider.overrideWithValue(FixedDesignRepository(design)),
      themeModeRepositoryProvider.overrideWithValue(
        FixedThemeModeRepository(brightness == Brightness.dark ? ThemeMode.dark : ThemeMode.light),
      ),
      ...overrides,
    ],
  );
  await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const MetaTraderXApp()));
  await tester.pumpAndSettle();
  return container;
}

/// Unmounts the app and disposes [container] inside the test body, so timers
/// owned by providers are gone before flutter_test checks for pending ones.
Future<void> disposeFullApp(WidgetTester tester, ProviderContainer container) async {
  await tester.pumpWidget(const SizedBox());
  container.dispose();
}
