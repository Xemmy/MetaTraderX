import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:android_app/core/theme/app_colors.dart';
import 'package:android_app/core/theme/app_theme.dart';
import 'package:android_app/core/theme/app_tokens.dart';
import 'package:android_app/core/theme/theme_context.dart';

void main() {
  group('AppTokens palette', () {
    test('light and dark resolve to the specified palette', () {
      expect(AppTokens.dark.background, AppColors.darkBackground);
      expect(AppTokens.dark.surface, AppColors.darkSurface);
      expect(AppTokens.dark.brand, AppColors.darkBrand);
      expect(AppTokens.dark.brightness, Brightness.dark);
      expect(AppTokens.dark.isDark, isTrue);

      expect(AppTokens.light.background, AppColors.lightBackground);
      expect(AppTokens.light.surface, AppColors.lightSurface);
      expect(AppTokens.light.brand, AppColors.lightBrand);
      expect(AppTokens.light.brightness, Brightness.light);
      expect(AppTokens.light.isDark, isFalse);
    });

    test('every semantic colour differs between the two themes', () {
      // Guards against a half-finished light theme -- the exact failure the
      // token layer exists to fix, where light mode was an unstyled seed.
      expect(AppTokens.light.background, isNot(AppTokens.dark.background));
      expect(AppTokens.light.surface, isNot(AppTokens.dark.surface));
      expect(AppTokens.light.border, isNot(AppTokens.dark.border));
      expect(AppTokens.light.textPrimary, isNot(AppTokens.dark.textPrimary));
      expect(AppTokens.light.textSecondary, isNot(AppTokens.dark.textSecondary));
      expect(AppTokens.light.brand, isNot(AppTokens.dark.brand));
      expect(AppTokens.light.positive, isNot(AppTokens.dark.positive));
      expect(AppTokens.light.negative, isNot(AppTokens.dark.negative));
    });
  });

  group('pnl', () {
    test('maps profit to positive and loss to negative', () {
      expect(AppTokens.dark.pnl(12.5), AppTokens.dark.positive);
      expect(AppTokens.dark.pnl(-12.5), AppTokens.dark.negative);
      expect(AppTokens.light.pnl(0.01), AppTokens.light.positive);
      expect(AppTokens.light.pnl(-0.01), AppTokens.light.negative);
    });

    test('maps exactly zero to secondary text, not to profit', () {
      // A basket sitting flat is not a winning one; colouring it green
      // overstates it.
      expect(AppTokens.dark.pnl(0), AppTokens.dark.textSecondary);
      expect(AppTokens.dark.pnl(0.0), AppTokens.dark.textSecondary);
      expect(AppTokens.light.pnl(0), AppTokens.light.textSecondary);
    });
  });

  group('fillOf / strokeOf', () {
    test('keep the hue and only lower the alpha', () {
      final fill = AppTokens.dark.fillOf(AppTokens.dark.brand);
      expect(fill.r, AppTokens.dark.brand.r);
      expect(fill.g, AppTokens.dark.brand.g);
      expect(fill.b, AppTokens.dark.brand.b);
      expect(fill.a, lessThan(1.0));
    });

    test('tint light mode more weakly than dark', () {
      // The same alpha over white reads far louder than over obsidian.
      expect(
        AppTokens.light.fillOf(AppTokens.light.brand).a,
        lessThan(AppTokens.dark.fillOf(AppTokens.dark.brand).a),
      );
    });

    test('stroke is stronger than its matching fill', () {
      expect(
        AppTokens.dark.strokeOf(AppTokens.dark.negative).a,
        greaterThan(AppTokens.dark.fillOf(AppTokens.dark.negative).a),
      );
    });
  });

  group('cardShadow', () {
    test('is empty in dark mode and present in light mode', () {
      // On an obsidian ground a shadow is invisible; the 1px border carries
      // the separation instead.
      expect(AppTokens.dark.cardShadow, isEmpty);
      expect(AppTokens.light.cardShadow, isNotEmpty);
    });
  });

  group('lerp', () {
    test('returns the endpoints exactly at t=0 and t=1', () {
      final atStart = AppTokens.dark.lerp(AppTokens.light, 0);
      expect(atStart.background, AppTokens.dark.background);
      expect(atStart.brightness, Brightness.dark);

      final atEnd = AppTokens.dark.lerp(AppTokens.light, 1);
      expect(atEnd.background, AppTokens.light.background);
      expect(atEnd.brightness, Brightness.light);
    });

    test('flips brightness at the midpoint rather than interpolating it', () {
      // Brightness is discrete: there is no half-dark. Flipping at 0.5 keeps
      // isDark-dependent helpers self-consistent through the fade.
      expect(AppTokens.dark.lerp(AppTokens.light, 0.49).brightness, Brightness.dark);
      expect(AppTokens.dark.lerp(AppTokens.light, 0.51).brightness, Brightness.light);
    });

    test('is a no-op against a foreign extension', () {
      expect(AppTokens.dark.lerp(null, 0.5), AppTokens.dark);
    });
  });

  group('copyWith', () {
    test('replaces only the named field', () {
      final custom = AppTokens.dark.copyWith(positive: const Color(0xFF123456));
      expect(custom.positive, const Color(0xFF123456));
      expect(custom.negative, AppTokens.dark.negative);
      expect(custom.background, AppTokens.dark.background);
    });
  });

  group('context.tokens', () {
    testWidgets('reads the extension registered by AppTheme', (tester) async {
      late AppTokens seen;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Builder(
            builder: (context) {
              seen = context.tokens;
              return const SizedBox();
            },
          ),
        ),
      );
      expect(seen.brightness, Brightness.light);
      expect(seen.brand, AppColors.lightBrand);
    });

    testWidgets('falls back to dark when no theme extension is registered', (tester) async {
      // ~20 existing widget tests pump a bare MaterialApp with no theme. This
      // fallback is what keeps them working once their widgets read tokens --
      // a `!` here would null-crash every one of them.
      late AppTokens seen;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              seen = context.tokens;
              return const SizedBox();
            },
          ),
        ),
      );
      expect(seen, AppTokens.dark);
    });
  });

  group('AppTheme', () {
    test('maps the Material slots existing widgets already read', () {
      // These four are load-bearing for migration: ~90 widgets read them
      // today and must pick up the new language without being touched.
      final dark = AppTheme.dark();
      expect(dark.colorScheme.outline, AppTokens.dark.textSecondary);
      expect(dark.colorScheme.outlineVariant, AppTokens.dark.border);
      expect(dark.colorScheme.error, AppTokens.dark.negative);
      expect(dark.colorScheme.surfaceContainerHighest, AppTokens.dark.surfaceRaised);

      final light = AppTheme.light();
      expect(light.colorScheme.outline, AppTokens.light.textSecondary);
      expect(light.colorScheme.outlineVariant, AppTokens.light.border);
      expect(light.colorScheme.error, AppTokens.light.negative);
      expect(light.colorScheme.surfaceContainerHighest, AppTokens.light.surfaceRaised);
    });

    test('registers AppTokens as a theme extension for both brightnesses', () {
      expect(AppTheme.dark().extension<AppTokens>(), AppTokens.dark);
      expect(AppTheme.light().extension<AppTokens>(), AppTokens.light);
    });

    test('scaffold background is the token background, not a Material default', () {
      expect(AppTheme.dark().scaffoldBackgroundColor, AppColors.darkBackground);
      expect(AppTheme.light().scaffoldBackgroundColor, AppColors.lightBackground);
    });
  });
}
