import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Source-scanning guard in the shape of `no_raw_colors_test.dart`, which is
/// the only reason raw colour literals stayed gone once they were swept.
///
/// **What it bans:** a hardcoded currency symbol immediately in front of an
/// interpolated value -- `'\$${amount.toStringAsFixed(2)}'`. That is the
/// pattern that renders `$1,234.56` on a EUR account, and there were 18 of
/// them across 11 files before the sweep.
///
/// **What it deliberately allows:** a `$` used as a unit *label* rather than
/// a value prefix (`'Target (\$)'`, `'RISK \$'`) and worked-example copy
/// (`'+\$80 on one leg'`). Those are prose about dollars, not a figure
/// claiming to be the trader's own money, and banning them would make the
/// rule so noisy it would get suppressed. Sweeping them is a separate,
/// smaller judgement call about copy.
///
/// The fix for a failure is `formatMoney(amount, currency)` with the account
/// currency threaded in -- never a different hardcoded symbol.
void main() {
  test('no hardcoded currency symbol prefixes an interpolated value', () {
    // A literal `$` (escaped in Dart source as `\$`) immediately followed by
    // a `${...}` interpolation.
    final offender = RegExp(r'\\\$\$\{');

    final offenders = <String>[];
    final lib = Directory('lib');
    for (final entity in lib.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (offender.hasMatch(lines[i])) {
          offenders.add('${entity.path}:${i + 1}: ${lines[i].trim()}');
        }
      }
    }

    expect(
      offenders,
      isEmpty,
      reason: 'Hardcoded currency symbol in front of a live value. Use '
          'formatMoney(amount, currency) with the account currency:\n'
          '${offenders.join('\n')}',
    );
  });
}
