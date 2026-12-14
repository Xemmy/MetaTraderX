#!/usr/bin/env python
"""UI rule scanner: counts design-system violations in lib/, ratcheted.

Standard library only, Python 3.7+, no Flutter SDK needed. The rules live in
tool/ui_rules.json; test/ui_rules_test.dart runs the same manifest inside
`flutter test`, so each rule is written once.

    python tool/ui_scan.py                 # compare with the baseline, exit 1 if any count rose
    python tool/ui_scan.py --list RULE     # print every hit of one rule
    python tool/ui_scan.py --files a.dart  # print hits in these files (for an editor hook)
    python tool/ui_scan.py --update        # rewrite the baseline after counts went down

Run from anywhere; paths resolve against this file's package (android_app/).
"""
from __future__ import print_function

import argparse
import io
import json
import os
import re
import sys

PKG = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RULES = os.path.join(PKG, 'tool', 'ui_rules.json')
BASELINE = os.path.join(PKG, 'tool', 'ui_scan_baseline.json')


def load_rules(path=RULES):
    with io.open(path, encoding='utf-8') as f:
        rules = json.load(f)['rules']
    for r in rules:
        r['_re'] = re.compile(r['pattern'])
        r['_near'] = re.compile(r['unless_nearby']) if r.get('unless_nearby') else None
    return rules


def dart_files(lib_dir):
    for dirpath, _, files in os.walk(lib_dir):
        for name in sorted(files):
            if name.endswith('.dart'):
                yield os.path.join(dirpath, name)


def scan_text(rule, rel, lines):
    """Line numbers (1-based) in one file that break one rule."""
    if any(rel.startswith(p) for p in rule.get('exempt', [])):
        return []
    hits = []
    window = int(rule.get('window', 0))
    for i, line in enumerate(lines):
        stripped = line.lstrip()
        if stripped.startswith('//'):
            continue
        if not rule['_re'].search(line):
            continue
        if rule['_near'] is not None:
            lo, hi = max(0, i - window), min(len(lines), i + window + 1)
            if any(rule['_near'].search(l) for l in lines[lo:hi]):
                continue
        hits.append(i + 1)
    return hits


def scan(lib_dir, rules, only=None):
    """{rule_id: [(rel_path, line), ...]} over lib_dir (or only these files)."""
    out = {r['id']: [] for r in rules}
    paths = only if only is not None else list(dart_files(lib_dir))
    for path in paths:
        rel = os.path.relpath(os.path.abspath(path), lib_dir).replace(os.sep, '/')
        if rel.startswith('..') or not rel.endswith('.dart'):
            continue
        with io.open(path, encoding='utf-8', errors='replace') as f:
            lines = f.read().split('\n')
        for r in rules:
            for n in scan_text(r, rel, lines):
                out[r['id']].append((rel, n))
    return out


def main(argv=None):
    ap = argparse.ArgumentParser(description='UI rule scanner (ratcheted).')
    ap.add_argument('--lib', default=os.path.join(PKG, 'lib'))
    ap.add_argument('--rules', default=RULES)
    ap.add_argument('--baseline', default=BASELINE)
    ap.add_argument('--list', metavar='RULE', help='print every hit of one rule')
    ap.add_argument('--files', nargs='*', help='print hits in these files only')
    ap.add_argument('--update', action='store_true', help='write current counts as the baseline')
    args = ap.parse_args(argv)

    rules = load_rules(args.rules)
    lib = os.path.abspath(args.lib)

    if args.files is not None:
        hits = scan(lib, rules, only=[f for f in args.files if f.endswith('.dart')])
        found = False
        for r in rules:
            for rel, n in hits[r['id']]:
                found = True
                print('lib/%s:%d  %s -- %s' % (rel, n, r['id'], r['why']))
        # Advisory: the ratchet decides failure, not a hit in one file.
        return 0 if not found else 0

    hits = scan(lib, rules)
    counts = {k: len(v) for k, v in hits.items()}

    if args.list:
        for rel, n in hits.get(args.list, []):
            print('lib/%s:%d' % (rel, n))
        return 0

    if args.update:
        with io.open(args.baseline, 'w', encoding='utf-8', newline='\n') as f:
            f.write(json.dumps(counts, indent=2, sort_keys=True) + '\n')
        print('baseline written: %s' % os.path.relpath(args.baseline, PKG))
        return 0

    baseline = {}
    if os.path.exists(args.baseline):
        with io.open(args.baseline, encoding='utf-8') as f:
            baseline = json.load(f)
    failed = False
    for r in rules:
        rid, now = r['id'], counts[r['id']]
        was = baseline.get(rid)
        if was is None:
            status = 'NEW RULE (no baseline; run --update)'
            failed = failed or now > 0
        elif now > was:
            status = 'ROSE from %d -- fix the new hits (see --list %s)' % (was, rid)
            failed = True
        elif now < was:
            status = 'down from %d -- run --update to lock it in' % was
        else:
            status = 'ok'
        print('%-34s %4d  %s' % (rid, now, status))
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main())
