#!/usr/bin/env python
"""Claude Code PostToolUse hook: quick checks after an Edit/Write.

Reads the hook JSON on stdin and looks at tool_input.file_path:
  * android_app/lib/**.dart -> UI rule hits in that file (advisory), and the
    ratchet over all of lib/ (exit 2 if any rule's count rose).
  * bridge schemas, relay.ts, the app's websocket_service.dart, mt5_ea/** ->
    the wire audit (exit 2 if it fails).
Exit 2 sends stderr back to Claude; exit 0 is silent. Stdlib only.
"""
import json
import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))


def run(args, cwd):
    p = subprocess.run([sys.executable, '-I'] + args, cwd=cwd, stdout=subprocess.PIPE,
                       stderr=subprocess.STDOUT, universal_newlines=True)
    return p.returncode, p.stdout


def main():
    try:
        data = json.load(sys.stdin)
    except ValueError:
        return 0
    path = (data.get('tool_input') or {}).get('file_path') or ''
    if not path:
        return 0
    rel = os.path.relpath(os.path.abspath(path), ROOT).replace(os.sep, '/')
    problems = []

    if rel.startswith('android_app/lib/') and rel.endswith('.dart'):
        app = os.path.join(ROOT, 'android_app')
        _, hits = run(['tool/ui_scan.py', '--files', os.path.abspath(path)], app)
        code, ratchet = run(['tool/ui_scan.py'], app)
        if code != 0:
            problems.append('UI rule count rose (android_app/tool/ui_scan.py):\n' + ratchet
                            + ('\nHits in the edited file:\n' + hits if hits.strip() else ''))

    wire = (rel.startswith('vps_bridge/src/schemas/') or rel == 'vps_bridge/src/relay.ts'
            or rel == 'android_app/lib/core/network/websocket_service.dart'
            or (rel.startswith('mt5_ea/') and rel.endswith(('.mq5', '.mqh'))))
    if wire:
        code, out = run(['scripts/check_wiring.py', '--all'], ROOT)
        if code != 0:
            problems.append('Wire audit failed (scripts/check_wiring.py --all):\n' + out)

    if problems:
        sys.stderr.write('\n\n'.join(problems))
        return 2
    return 0


if __name__ == '__main__':
    sys.exit(main())
