#!/usr/bin/env python
"""Self-test for ui_scan.py. Standard library only.

    python tool/test_ui_scan.py
"""
import io
import json
import os
import shutil
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ui_scan  # noqa: E402


class UiScanCase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix='ui_scan_')
        self.lib = os.path.join(self.tmp, 'lib')
        self.rules = ui_scan.load_rules()

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def put(self, rel, text):
        path = os.path.join(self.lib, rel)
        if not os.path.isdir(os.path.dirname(path)):
            os.makedirs(os.path.dirname(path))
        with io.open(path, 'w', encoding='utf-8') as f:
            f.write(text)
        return path

    def counts(self):
        return {k: len(v) for k, v in ui_scan.scan(self.lib, self.rules).items()}

    def test_every_rule_in_the_manifest_compiles_and_explains_itself(self):
        ids = [r['id'] for r in self.rules]
        self.assertEqual(len(ids), len(set(ids)))
        for r in self.rules:
            self.assertTrue(r['why'].strip(), r['id'])

    def test_each_rule_fires_on_a_violation(self):
        self.put('a.dart', '\n'.join([
            'HapticFeedback.lightImpact();',
            "Text('x', style: TextStyle(color: Colors.white, fontSize: 12));",
            'BorderRadius.circular(8);',
            'showDialog<bool>(context: c, builder: b);',
            "Text('Deploy Strategy X now');",
            'keyboardType: const TextInputType.numberWithOptions(decimal: true),',
        ]))
        c = self.counts()
        for rid in ('raw_haptics', 'white_on_accent', 'literal_font_size', 'literal_radius',
                    'hand_rolled_confirm', 'strategy_code_in_copy', 'decimal_field_without_formatter'):
            self.assertEqual(c[rid], 1, rid)

    def test_exempt_paths_comments_and_nearby_formatters_do_not_count(self):
        self.put('core/theme/app_theme.dart', 'onError: Colors.white, fontSize: 12')
        self.put('core/feedback/app_haptics.dart', 'HapticFeedback.selectionClick();')
        self.put('core/help/help_catalog.dart', "term: 'Grid (Strategy X)',")
        self.put('b.dart', '\n'.join([
            '// HapticFeedback.lightImpact(); in a comment',
            'TextField(',
            '  keyboardType: const TextInputType.numberWithOptions(decimal: true),',
            '  inputFormatters: decimalInputFormatters,',
            ')',
            'keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),',
        ]))
        self.assertEqual(sum(self.counts().values()), 0, self.counts())

    def test_ratchet_fails_when_a_count_rises_and_passes_when_it_falls(self):
        baseline = os.path.join(self.tmp, 'baseline.json')
        self.put('a.dart', 'BorderRadius.circular(8);\nBorderRadius.circular(4);')
        args = ['--lib', self.lib, '--baseline', baseline]
        self.assertEqual(ui_scan.main(args + ['--update']), 0)
        self.assertEqual(json.load(io.open(baseline))['literal_radius'], 2)
        self.assertEqual(ui_scan.main(args), 0)
        self.put('c.dart', 'BorderRadius.circular(2);')
        self.assertEqual(ui_scan.main(args), 1)
        os.remove(os.path.join(self.lib, 'c.dart'))
        self.put('a.dart', 'BorderRadius.circular(8);')
        self.assertEqual(ui_scan.main(args), 0)

    def test_files_mode_only_reads_the_files_given(self):
        a = self.put('a.dart', 'BorderRadius.circular(8);')
        self.put('b.dart', 'BorderRadius.circular(8);')
        hits = ui_scan.scan(self.lib, self.rules, only=[a])
        self.assertEqual(hits['literal_radius'], [('a.dart', 1)])

    def test_the_real_tree_is_within_its_baseline(self):
        self.assertEqual(ui_scan.main([]), 0)


if __name__ == '__main__':
    unittest.main(verbosity=1)
