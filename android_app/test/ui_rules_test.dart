import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Runs tool/ui_rules.json -- the same manifest tool/ui_scan.py reads in CI
/// and in the Claude edit hook -- against lib/, and fails when a rule's count
/// rises above tool/ui_scan_baseline.json. Counts may go down (then lower
/// the baseline with `python tool/ui_scan.py --update`), never up.
///
/// Matching mirrors ui_scan.py's scan_text: per line, `//` comment lines
/// skipped, exempt prefixes relative to lib/, and `unless_nearby` looked for
/// within `window` lines either side.
void main() {
  final manifest = jsonDecode(File('tool/ui_rules.json').readAsStringSync()) as Map<String, dynamic>;
  final rules = (manifest['rules'] as List).cast<Map<String, dynamic>>();
  final baseline = (jsonDecode(File('tool/ui_scan_baseline.json').readAsStringSync()) as Map<String, dynamic>)
      .map((k, v) => MapEntry(k, v as int));

  final files = Directory('lib')
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .map((f) => (rel: f.path.replaceAll(r'\', '/').substring('lib/'.length), lines: f.readAsLinesSync()))
      .toList();

  List<String> hitsFor(Map<String, dynamic> rule) {
    final pattern = RegExp(rule['pattern'] as String);
    final near = rule['unless_nearby'] == null ? null : RegExp(rule['unless_nearby'] as String);
    final window = (rule['window'] as int?) ?? 0;
    final exempt = ((rule['exempt'] as List?) ?? const []).cast<String>();
    final hits = <String>[];
    for (final file in files) {
      if (exempt.any(file.rel.startsWith)) continue;
      final lines = file.lines;
      for (var i = 0; i < lines.length; i++) {
        if (lines[i].trimLeft().startsWith('//')) continue;
        if (!pattern.hasMatch(lines[i])) continue;
        if (near != null) {
          final lo = i - window < 0 ? 0 : i - window;
          final hi = i + window + 1 > lines.length ? lines.length : i + window + 1;
          if (lines.sublist(lo, hi).any(near.hasMatch)) continue;
        }
        hits.add('lib/${file.rel}:${i + 1}');
      }
    }
    return hits;
  }

  for (final rule in rules) {
    final id = rule['id'] as String;
    test('UI rule $id stays within its baseline', () {
      final hits = hitsFor(rule);
      final allowed = baseline[id];
      expect(allowed, isNotNull, reason: 'no baseline for $id: run python tool/ui_scan.py --update');
      expect(hits.length, lessThanOrEqualTo(allowed!),
          reason: '${rule['why']}\nNew hits are among:\n${hits.join('\n')}');
    });
  }
}
