import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Phase 12: the colour-literal sweep is only worth doing if it stays done.
///
/// Walks every `.dart` file under `lib/` and fails if any of them, outside
/// the two documented exemptions below, spells out a raw `Colors.xxx` or
/// `Color(0xAARRGGBB)` literal instead of going through `context.tokens`
/// (`AppTokens`, `lib/core/theme/theme_context.dart`).
///
/// Modelled on `design_token_parity_test.dart`'s file-scanning approach: a
/// plain source-text search over `lib/`, relative to the package root --
/// `flutter test` always runs with the package directory (`android_app/`) as
/// the working directory, same assumption `design_token_parity_test.dart`
/// makes with its own `../docs/...` path.
void main() {
  final libDir = Directory('lib');

  /// `lib/core/theme/` IS the token layer -- `app_colors.dart` is the one
  /// place a hex literal is allowed to exist at all (see its own doc
  /// comment), and the rest of `core/theme/` (app_theme.dart, app_tokens.dart,
  /// ...) legitimately reads `Colors.black`/`Colors.white`/`Colors.transparent`
  /// while wiring Material's ColorScheme/CardTheme/etc. up to those tokens.
  bool isExempt(String relativePath) {
    if (relativePath.startsWith('core/theme/')) return true;

    // TradingView's own dark-chart canvas colour (`#131722`) -- not part of
    // this app's UI, so it deliberately never goes through AppTokens; see
    // the comment at its call site for why matching it prevents a load
    // flash.
    if (relativePath == 'features/activity/screens/tradingview_chart_screen.dart') return true;

    return false;
  }

  // Negative lookbehind excludes `AppColors.xxx` -- that's the token
  // layer's own namespace, not the raw `dart:ui`/material `Colors` class.
  //
  // `Color.fromARGB`/`Color.fromRGBO` are matched too. They were the way
  // round this test: neither is a `Colors.` member nor a `Color(0x...)`
  // literal, so both could have reintroduced a hard-coded colour with the
  // suite still green.
  final rawColorPattern = RegExp(
    r'(?<![A-Za-z])Colors\.\w+'
    r'|(?<![A-Za-z])Color\(0x[0-9A-Fa-f]+\)'
    r'|(?<![A-Za-z])Color\.from(?:ARGB|RGBO)\b',
  );

  test('lib/ has no raw Colors.*/Color(0x...) literals outside the token layer', () {
    expect(libDir.existsSync(), isTrue, reason: 'expected ${libDir.path} to exist');

    final offenders = <String>[];

    for (final entity in libDir.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;

      final relativePath = entity.path.substring(libDir.path.length + 1).replaceAll('\\', '/');
      if (isExempt(relativePath)) continue;

      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        for (final match in rawColorPattern.allMatches(lines[i])) {
          offenders.add('$relativePath:${i + 1}: ${match.group(0)}');
        }
      }
    }

    expect(
      offenders,
      isEmpty,
      reason: 'Raw colour literal(s) found outside lib/core/theme/ and the documented '
          'tradingview_chart_screen.dart exemption. Route these through context.tokens '
          '(AppTokens) instead:\n${offenders.join('\n')}',
    );
  });
}
