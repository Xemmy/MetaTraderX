import 'dart:io';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:android_app/core/theme/app_colors.dart';

/// Holds the React design spec and the Flutter token layer to the same hex
/// values.
///
/// `docs/design/metatraderx_dashboard_reference.jsx` exists to be the thing
/// you look at when a widget's colour is in question. That only works while
/// it is actually true. "Keep the spec in sync" is a convention, and
/// conventions rot; this makes it a failing build instead.
///
/// The .jsx is not built or linted by any workflow (all three are
/// `paths:`-filtered away from `docs/`), so this test is the *only* thing
/// checking it. It runs inside the normal `flutter test`.
void main() {
  /// Resolved from this file's own location so it works regardless of the
  /// directory `flutter test` is invoked from.
  final referenceFile = File('../docs/design/metatraderx_dashboard_reference.jsx');

  test('the React design reference uses the same palette as AppColors', () {
    if (!referenceFile.existsSync()) {
      // Skipped rather than failed on purpose: the app's own test suite must
      // never hard-depend on a docs file being present, or checking out
      // android_app/ alone would go red for a reason that has nothing to do
      // with the app.
      markTestSkipped(
        'docs/design/metatraderx_dashboard_reference.jsx not found at '
        '${referenceFile.absolute.path} -- skipping design-token parity.',
      );
      return;
    }

    final source = referenceFile.readAsStringSync();
    final tokens = _parseTokens(source);

    expect(
      tokens.keys.toSet(),
      {'dark', 'light'},
      reason: 'the reference should declare exactly a dark and a light token set',
    );

    final expected = {
      'dark': {
        'background': AppColors.darkBackground,
        'surface': AppColors.darkSurface,
        'surfaceRaised': AppColors.darkSurfaceRaised,
        'border': AppColors.darkBorder,
        'textPrimary': AppColors.darkTextPrimary,
        'textSecondary': AppColors.darkTextSecondary,
        'brand': AppColors.darkBrand,
        'positive': AppColors.darkPositive,
        'negative': AppColors.darkNegative,
      },
      'light': {
        'background': AppColors.lightBackground,
        'surface': AppColors.lightSurface,
        'surfaceRaised': AppColors.lightSurfaceRaised,
        'border': AppColors.lightBorder,
        'textPrimary': AppColors.lightTextPrimary,
        'textSecondary': AppColors.lightTextSecondary,
        'brand': AppColors.lightBrand,
        'positive': AppColors.lightPositive,
        'negative': AppColors.lightNegative,
      },
    };

    for (final theme in expected.keys) {
      for (final entry in expected[theme]!.entries) {
        final actual = tokens[theme]?[entry.key];
        expect(
          actual,
          isNotNull,
          reason: 'the reference is missing TOKENS.$theme.${entry.key}',
        );
        expect(
          actual,
          _hex(entry.value),
          reason: 'TOKENS.$theme.${entry.key} has drifted from AppColors. '
              'Update docs/design/metatraderx_dashboard_reference.jsx, or '
              'app_colors.dart, so the spec and the app agree again.',
        );
      }

      expect(
        tokens[theme]!.keys.toSet().difference(expected[theme]!.keys.toSet()),
        isEmpty,
        reason: 'the reference declares TOKENS.$theme keys with no AppColors counterpart',
      );
    }
  });
}

String _hex(Color c) =>
    '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).toUpperCase().padLeft(6, '0')}';

/// Pulls `TOKENS = { dark: { key: '#RRGGBB', ... }, light: { ... } }` out of
/// the reference file.
///
/// A regex rather than a JS parser: the shape being matched is fixed by the
/// file's own header comment, and anything that breaks the match fails the
/// test loudly rather than passing silently.
Map<String, Map<String, String>> _parseTokens(String source) {
  final tokensBlock = RegExp(r'const\s+TOKENS\s*=\s*\{(.*?)\n\};', dotAll: true).firstMatch(source);
  expect(tokensBlock, isNotNull, reason: 'could not find a `const TOKENS = {...};` block');

  final result = <String, Map<String, String>>{};
  final themePattern = RegExp(r'(\w+)\s*:\s*\{(.*?)\}', dotAll: true);
  final entryPattern = RegExp(r"(\w+)\s*:\s*'(#[0-9A-Fa-f]{6})'");

  for (final theme in themePattern.allMatches(tokensBlock!.group(1)!)) {
    result[theme.group(1)!] = {
      for (final e in entryPattern.allMatches(theme.group(2)!)) e.group(1)!: e.group(2)!.toUpperCase(),
    };
  }
  return result;
}
