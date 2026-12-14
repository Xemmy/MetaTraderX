#!/usr/bin/env python
"""Self-test for check_wiring.py. Standard library only.

    python scripts/test_check_wiring.py

Each case builds a minimal three-tier tree in a temp folder and breaks one
rule, so a parser change that silently stops seeing a tier fails here.
"""
import io
import os
import shutil
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check_wiring  # noqa: E402

TYPES = '''export const MESSAGE_TYPES = [
  "EXECUTE_ORDER",
  // a comment with "NOT_A_TYPE" in it
  "GET_NEWS",
  "PING",
] as const;
export type MessageType = (typeof MESSAGE_TYPES)[number];
'''
VALIDATOR = '''export const payloadValidators = {
  EXECUTE_ORDER: ajv.compile(a),
  GET_NEWS: ajv.compile(b),
  PING: ajv.compile(c),
};
'''
RELAY = '''export const forwardedToEa: MessageType[] = [
  "EXECUTE_ORDER",
];
'''
APP = '''class S {
  bool a() => _sendSigned('EXECUTE_ORDER', p);
  bool b() => _sendSigned(
        'GET_NEWS',
        p,
      );
  // bool c() => _sendSigned('COMMENTED_OUT', p);
}
'''
EA = '''void OnLine(string type) {
   if(type == "PING") SendPong();
   else if(type == "EXECUTE_ORDER") Exec();
   // else if(type == "IN_A_COMMENT") X();
}
'''


class WiringCase(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.mkdtemp(prefix='wiring_')
        self.files = {
            check_wiring.TYPES_TS: TYPES,
            check_wiring.VALIDATOR_TS: VALIDATOR,
            check_wiring.RELAY_TS: RELAY,
            check_wiring.APP_SERVICE: APP,
            check_wiring.EA_DIR + '/BridgeEA.mq5': EA,
        }
        self.write()

    def tearDown(self):
        shutil.rmtree(self.root, ignore_errors=True)

    def write(self):
        for rel, text in self.files.items():
            path = os.path.join(self.root, rel)
            if not os.path.isdir(os.path.dirname(path)):
                os.makedirs(os.path.dirname(path))
            with io.open(path, 'w', encoding='utf-8') as f:
                f.write(text)

    def edit(self, rel, old, new):
        self.assertIn(old, self.files[rel])
        self.files[rel] = self.files[rel].replace(old, new)
        self.write()

    def audit(self):
        return check_wiring.Wiring(self.root).audit_all()

    def test_consistent_tree_passes_and_comments_are_ignored(self):
        w = check_wiring.Wiring(self.root)
        self.assertEqual(w.message_types, ['EXECUTE_ORDER', 'GET_NEWS', 'PING'])
        self.assertEqual(w.app_sends, {'EXECUTE_ORDER', 'GET_NEWS'})
        self.assertEqual(set(w.ea_dispatch), {'PING', 'EXECUTE_ORDER'})
        self.assertEqual(self.audit(), ([], []))

    def test_app_sending_an_unknown_type_fails(self):
        self.edit(check_wiring.APP_SERVICE, "'GET_NEWS'", "'GET_NEWZ'")
        errors, _ = self.audit()
        self.assertTrue(any('GET_NEWZ' in e and 'not in MESSAGE_TYPES' in e for e in errors), errors)

    def test_forwarded_type_without_ea_branch_fails(self):
        self.edit(check_wiring.EA_DIR + '/BridgeEA.mq5', 'type == "EXECUTE_ORDER"', 'type == "EXEC"')
        errors, _ = self.audit()
        self.assertTrue(any('EXECUTE_ORDER is forwarded' in e for e in errors), errors)

    def test_branch_in_a_second_ea_file_counts(self):
        self.edit(check_wiring.EA_DIR + '/BridgeEA.mq5', 'type == "EXECUTE_ORDER"', 'type == "EXEC"')
        self.files[check_wiring.EA_DIR + '/Orders.mqh'] = 'if(type == "EXECUTE_ORDER") {}'
        self.write()
        errors, _ = self.audit()
        self.assertEqual(errors, [])

    def test_missing_validator_fails(self):
        self.edit(check_wiring.VALIDATOR_TS, '  GET_NEWS: ajv.compile(b),\n', '')
        errors, _ = self.audit()
        self.assertTrue(any('GET_NEWS has no payload validator' in e for e in errors), errors)

    def test_forwarding_an_unknown_type_fails(self):
        self.edit(check_wiring.RELAY_TS, '"EXECUTE_ORDER",', '"EXECUTE_ORDER",\n  "GHOST",')
        errors, _ = self.audit()
        self.assertTrue(any('GHOST' in e for e in errors), errors)

    def test_ea_branch_never_forwarded_is_a_warning_only(self):
        self.edit(check_wiring.EA_DIR + '/BridgeEA.mq5', 'Exec();', 'Exec();\n   else if(type == "GET_NEWS") N();')
        errors, warnings = self.audit()
        self.assertEqual(errors, [])
        self.assertTrue(any('GET_NEWS' in x for x in warnings), warnings)

    def test_kind_request_rejects_a_forwarded_type(self):
        w = check_wiring.Wiring(self.root)
        self.assertEqual(w.audit_type('GET_NEWS', 'request')[0], [])
        errors, _ = w.audit_type('EXECUTE_ORDER', 'request')
        self.assertTrue(any('forwardedToEa lists it' in e for e in errors), errors)

    def test_kind_command_needs_forwarding_and_a_branch(self):
        w = check_wiring.Wiring(self.root)
        self.assertEqual(w.audit_type('EXECUTE_ORDER', 'command')[0], [])
        errors, _ = w.audit_type('GET_NEWS', 'command')
        self.assertEqual(len(errors), 2, errors)

    def test_carries_reports_each_tier(self):
        self.files[check_wiring.SCHEMAS_DIR + '/executeOrder.schema.ts'] = 'properties: { stopLoss: {} }'
        self.files[check_wiring.APP_LIB + '/models/order.dart'] = "final stopLoss = json['stopLoss'];"
        self.write()
        result = dict(check_wiring.Wiring(self.root).carries('stopLoss'))
        self.assertEqual(len(result['bridge schemas']), 1)
        self.assertEqual(len(result['app']), 1)
        self.assertEqual(result['EA'], [])

    def test_cli_exit_codes(self):
        self.assertEqual(check_wiring.main(['--all', '--root', self.root]), 0)
        self.edit(check_wiring.APP_SERVICE, "'GET_NEWS'", "'GET_NEWZ'")
        self.assertEqual(check_wiring.main(['--all', '--root', self.root]), 1)


if __name__ == '__main__':
    unittest.main(verbosity=1)
