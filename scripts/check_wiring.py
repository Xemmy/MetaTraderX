#!/usr/bin/env python
"""Wire audit: is every message type registered consistently in all three tiers?

Standard library only; runs on Python 3.7+. Usage (from the repo root):

    python scripts/check_wiring.py --all
    python scripts/check_wiring.py --carries <payloadField>
    python scripts/check_wiring.py <MESSAGE_TYPE> [--kind command|request]

Sources it reads (paths relative to --root, default: this script's repo):

  bridge  vps_bridge/src/schemas/types.ts      MESSAGE_TYPES, the wire enum
          vps_bridge/src/schemas/validator.ts  payloadValidators keys
          vps_bridge/src/relay.ts              forwardedToEa (sent on to the EA)
  app     android_app/lib/core/network/websocket_service.dart  _sendSigned('TYPE', ...)
  EA      mt5_ea/*.mq5, mt5_ea/*.mqh            type == "TYPE" dispatch branches

--all fails (exit 1) when:
  * a type the app sends is not in MESSAGE_TYPES (the bridge would reject it);
  * a type in MESSAGE_TYPES has no payload validator;
  * a type in forwardedToEa is not in MESSAGE_TYPES;
  * a type in forwardedToEa has no EA dispatch branch (the EA would drop it).
It warns (exit 0) when the EA dispatches a type the bridge never forwards to it.

A "request" is answered by the bridge itself (GET_NEWS, Q_ASSISTANT...): it must
NOT be forwarded and needs no EA branch. A "command" must be forwarded and must
have an EA branch.

This is a reimplementation of the earlier .claude/skills/wire-command script,
written from its documented behaviour (docs/IMPROVEMENT_PLAN.md).
"""
from __future__ import print_function

import argparse
import io
import os
import re
import sys

TYPES_TS = 'vps_bridge/src/schemas/types.ts'
VALIDATOR_TS = 'vps_bridge/src/schemas/validator.ts'
RELAY_TS = 'vps_bridge/src/relay.ts'
SCHEMAS_DIR = 'vps_bridge/src/schemas'
APP_SERVICE = 'android_app/lib/core/network/websocket_service.dart'
APP_LIB = 'android_app/lib'
EA_DIR = 'mt5_ea'

_TYPE = r'[A-Z][A-Z0-9_]+'


def _read(root, rel):
    with io.open(os.path.join(root, rel), encoding='utf-8') as f:
        return f.read()


def _array_literal(src, name):
    """String items of `export const <name>... = [ ... ]`."""
    m = re.search(r'\b' + re.escape(name) + r'\b[^=]*=\s*\[(.*?)\]', src, re.S)
    if not m:
        raise ValueError('could not find the %s array' % name)
    body = re.sub(r'//[^\n]*', '', m.group(1))
    return re.findall(r'"(' + _TYPE + r')"', body)


def _strip_dart_comments(src):
    src = re.sub(r'/\*.*?\*/', '', src, flags=re.S)
    return re.sub(r'//[^\n]*', '', src)


def _strip_mql_comments(src):
    src = re.sub(r'/\*.*?\*/', '', src, flags=re.S)
    return re.sub(r'//[^\n]*', '', src)


class Wiring(object):
    def __init__(self, root):
        self.root = root
        self.message_types = _array_literal(_read(root, TYPES_TS), 'MESSAGE_TYPES')
        self.forwarded = _array_literal(_read(root, RELAY_TS), 'forwardedToEa')
        validator = re.sub(r'//[^\n]*', '', _read(root, VALIDATOR_TS))
        self.validators = set(re.findall(r'^\s*(' + _TYPE + r')\s*:', validator, re.M))
        app = _strip_dart_comments(_read(root, APP_SERVICE))
        self.app_sends = set(re.findall(r"_sendSigned\(\s*'(" + _TYPE + r")'", app))
        self.ea_dispatch = {}
        for path in self._ea_files():
            src = _strip_mql_comments(_read(root, path))
            for t in re.findall(r'\btype\s*==\s*"(' + _TYPE + r')"', src):
                self.ea_dispatch.setdefault(t, path)

    def _ea_files(self):
        base = os.path.join(self.root, EA_DIR)
        out = []
        for name in sorted(os.listdir(base)):
            if name.endswith('.mq5') or name.endswith('.mqh'):
                out.append(EA_DIR + '/' + name)
        return out

    # -- checks -----------------------------------------------------------
    def audit_all(self):
        errors, warnings = [], []
        known = set(self.message_types)
        if len(known) != len(self.message_types):
            dupes = sorted({t for t in self.message_types if self.message_types.count(t) > 1})
            errors.append('MESSAGE_TYPES lists a type twice: %s' % ', '.join(dupes))
        for t in sorted(self.app_sends - known):
            errors.append('app sends %s, which is not in MESSAGE_TYPES (%s): the bridge rejects it' % (t, TYPES_TS))
        for t in self.message_types:
            if t not in self.validators:
                errors.append('%s has no payload validator in %s' % (t, VALIDATOR_TS))
        for t in self.forwarded:
            if t not in known:
                errors.append('forwardedToEa lists %s, which is not in MESSAGE_TYPES' % t)
            if t not in self.ea_dispatch:
                errors.append('%s is forwarded to the EA but no EA file has a `type == "%s"` branch' % (t, t))
        for t in sorted(self.ea_dispatch):
            if t in known and t not in self.forwarded and t != 'PING':
                warnings.append('EA handles %s (%s) but the bridge never forwards it' % (t, self.ea_dispatch[t]))
        return errors, warnings

    def audit_type(self, t, kind):
        errors, notes = [], []
        if t not in self.message_types:
            errors.append('%s is not in MESSAGE_TYPES (%s)' % (t, TYPES_TS))
        if t not in self.validators:
            errors.append('%s has no payload validator in %s' % (t, VALIDATOR_TS))
        notes.append('app sends it: %s' % ('yes' if t in self.app_sends else 'no'))
        forwarded = t in self.forwarded
        ea = self.ea_dispatch.get(t)
        notes.append('forwarded to the EA: %s' % ('yes' if forwarded else 'no'))
        notes.append('EA dispatch branch: %s' % (ea or 'none'))
        if kind == 'command':
            if not forwarded:
                errors.append('%s is a command but relay.ts forwardedToEa does not list it' % t)
            if not ea:
                errors.append('%s is a command but no EA file dispatches it' % t)
        elif kind == 'request':
            if forwarded:
                errors.append('%s is a bridge-answered request but forwardedToEa lists it' % t)
            if ea:
                notes.append('note: the EA has a branch for it although the bridge answers it')
        return errors, notes

    def carries(self, field):
        """file:line hits for a payload field name, per tier."""
        pat = re.compile(r'\b' + re.escape(field) + r'\b')
        tiers = [
            ('bridge schemas', SCHEMAS_DIR, ('.ts',)),
            ('app', APP_LIB, ('.dart',)),
            ('EA', EA_DIR, ('.mq5', '.mqh')),
        ]
        out = []
        for label, rel, exts in tiers:
            hits = []
            base = os.path.join(self.root, rel)
            for dirpath, _, files in os.walk(base):
                for name in sorted(files):
                    if not name.endswith(exts) or name.endswith('.test.ts'):
                        continue
                    path = os.path.join(dirpath, name)
                    with io.open(path, encoding='utf-8', errors='replace') as f:
                        for n, line in enumerate(f, 1):
                            if pat.search(line):
                                hits.append('%s:%d' % (os.path.relpath(path, self.root).replace(os.sep, '/'), n))
            out.append((label, hits))
        return out


def main(argv=None):
    here = os.path.dirname(os.path.abspath(__file__))
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('type', nargs='?', help='one MESSAGE_TYPE to audit')
    ap.add_argument('--all', action='store_true', help='audit every type')
    ap.add_argument('--carries', metavar='FIELD', help='where a payload field appears in each tier')
    ap.add_argument('--kind', choices=('command', 'request'), help='with TYPE: what it must be')
    ap.add_argument('--root', default=os.path.dirname(here), help='repo root (default: this script\'s repo)')
    args = ap.parse_args(argv)

    if not (args.all or args.carries or args.type):
        ap.error('give --all, --carries FIELD or a MESSAGE_TYPE')

    w = Wiring(args.root)
    failed = False

    if args.all:
        errors, warnings = w.audit_all()
        print('wire audit: %d types, %d sent by the app, %d forwarded to the EA, %d EA branches'
              % (len(w.message_types), len(w.app_sends), len(w.forwarded), len(w.ea_dispatch)))
        for e in errors:
            print('ERROR  ' + e)
        for x in warnings:
            print('warn   ' + x)
        if not errors:
            print('OK: every type is registered consistently')
        failed = failed or bool(errors)

    if args.type:
        errors, notes = w.audit_type(args.type, args.kind)
        print('%s%s' % (args.type, ' (%s)' % args.kind if args.kind else ''))
        for n in notes:
            print('  ' + n)
        for e in errors:
            print('ERROR  ' + e)
        failed = failed or bool(errors)

    if args.carries:
        for label, hits in w.carries(args.carries):
            print('%s: %s' % (label, '%d hit(s)' % len(hits) if hits else 'N/A (not found)'))
            for h in hits[:40]:
                print('  ' + h)
            if len(hits) > 40:
                print('  ... %d more' % (len(hits) - 40))

    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main())
