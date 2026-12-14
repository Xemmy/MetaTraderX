import 'package:android_app/core/theme/app_design.dart';
import 'package:android_app/core/theme/app_shape.dart';
import 'package:android_app/core/theme/app_theme.dart';
import 'package:android_app/core/theme/app_tokens.dart';
import 'package:android_app/core/theme/design_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// WCAG contrast ratio between two opaque colours.
double _contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final hi = la > lb ? la : lb;
  final lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  group('AppDesign', () {
    test('classic is exactly the original palette and radii -- nothing about the default look moved', () {
      expect(identical(AppDesign.classic.tokens(Brightness.dark), AppTokens.dark), isTrue);
      expect(identical(AppDesign.classic.tokens(Brightness.light), AppTokens.light), isTrue);
      expect(AppDesign.classic.shape.card, AppShape.classic.card);
      expect(AppTheme.dark().colorScheme.onPrimary, AppTheme.dark(AppDesign.classic).colorScheme.onPrimary);
    });

    for (final design in AppDesign.values) {
      for (final brightness in Brightness.values) {
        test('${design.label} ${brightness.name}: text and brand are readable', () {
          final t = design.tokens(brightness);
          expect(t.brightness, brightness);
          expect(_contrast(t.textPrimary, t.surface), greaterThanOrEqualTo(7), reason: 'primary text on surface');
          expect(_contrast(t.textSecondary, t.surface), greaterThanOrEqualTo(3), reason: 'secondary text on surface');
          expect(_contrast(t.onBrand, t.brand), greaterThanOrEqualTo(3), reason: 'text on a brand fill');
          // BUY/SELL submit labels, the safety-lockout banner and swipe
          // backgrounds draw text on these fills (WCAG AA for normal text).
          expect(_contrast(t.onPositive, t.positive), greaterThanOrEqualTo(4.5), reason: 'text on a positive fill');
          expect(_contrast(t.onNegative, t.negative), greaterThanOrEqualTo(4.5), reason: 'text on a negative fill');
          expect(_contrast(t.positive, t.surface), greaterThanOrEqualTo(2.5), reason: 'profit on surface');
          expect(_contrast(t.negative, t.surface), greaterThanOrEqualTo(2.5), reason: 'loss on surface');
        });
      }

      test('${design.label}: light and dark are genuinely different palettes', () {
        final dark = design.tokens(Brightness.dark);
        final light = design.tokens(Brightness.light);
        expect(light.background, isNot(dark.background));
        expect(light.textPrimary, isNot(dark.textPrimary));
      });

      test('${design.label}: the theme registers its tokens and radii', () {
        final theme = AppTheme.dark(design);
        expect(theme.extension<AppTokens>(), isNotNull);
        expect(theme.extension<AppShape>()!.card, design.shape.card);
        expect(theme.colorScheme.onPrimary, design.tokens(Brightness.dark).onBrand);
      });

      test('${design.label}: every ColorScheme slot the app reads maps to a token', () {
        for (final brightness in Brightness.values) {
          final t = design.tokens(brightness);
          final scheme = (brightness == Brightness.dark ? AppTheme.dark(design) : AppTheme.light(design)).colorScheme;
          // Unset slots fell back to Material defaults (onSurfaceVariant was
          // drawn as primary text; tertiary* as the profit colour).
          expect(scheme.onSurfaceVariant, t.textSecondary);
          expect(scheme.onError, t.onNegative);
          expect(scheme.onSecondary, t.onPositive);
          expect(scheme.tertiary, t.accent2);
          expect(scheme.onTertiaryContainer, t.textPrimary);
          expect(scheme.inverseSurface, t.textPrimary);
          expect(scheme.onInverseSurface, t.background);
        }
      });
    }

    test('ids round-trip and an unknown id falls back to classic', () {
      for (final d in AppDesign.values) {
        expect(AppDesign.fromId(d.id), d);
      }
      expect(AppDesign.fromId('from-the-future'), AppDesign.classic);
      expect(AppDesign.fromId(null), AppDesign.classic);
    });
  });

  group('designProvider', () {
    test('starts classic, persists a choice, and loads it back', () async {
      SharedPreferences.setMockInitialValues(const {});
      final container = ProviderContainer();
      addTearDown(container.dispose);
      expect(container.read(designProvider), AppDesign.classic);

      container.read(designProvider.notifier).setDesign(AppDesign.aurora);
      expect(container.read(designProvider), AppDesign.aurora);
      await Future<void>.delayed(Duration.zero);

      expect(await DesignRepository().load(), AppDesign.aurora);
    });
  });
}
