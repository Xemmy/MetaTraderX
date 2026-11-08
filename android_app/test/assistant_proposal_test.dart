import 'package:android_app/core/models/assistant_proposal.dart';
import 'package:flutter_test/flutter_test.dart';

AssistantProposal? _parse(Object? json) => AssistantProposal.fromJson(json, accountId: 'a', now: DateTime(2026, 11, 8));

Map<String, Object?> _ea(Map<String, Object?> payload) => {'id': 'p1', 'command': 'SET_EA_CONFIG', 'payload': payload};

void main() {
  test('accepts a valid Auto SL proposal and builds the typed payload with the ai- requestId', () {
    final p = _parse(_ea({
      'manualRiskGuard': {'enabled': true, 'riskPercent': 1.5}
    }))!;
    final out = p.toSetEaConfigPayload('ai-p1')!.toJson();
    expect(out['requestId'], 'ai-p1');
    expect(out['manualRiskGuard'], {'enabled': true, 'riskPercent': 1.5});
  });

  test('strips requestId from the incoming payload', () {
    final p = _parse(_ea({
      'requestId': 'evil',
      'killSwitch': {'maxDrawdownPercent': 8}
    }))!;
    expect(p.payload.containsKey('requestId'), isFalse);
  });

  group('drops (null) anything suspicious', () {
    final bad = <String, Object?>{
      'unknown command': {'id': 'p', 'command': 'EXECUTE_ORDER', 'payload': <String, Object?>{}},
      'close all': {'id': 'p', 'command': 'NUKE_ALL', 'payload': <String, Object?>{}},
      'unsupported by app': {'id': 'p', 'command': 'SET_TIME_EXIT_RULE', 'payload': {'enabled': true}},
      'unknown group': _ea({
        'rescue': {'maxConcurrent': 1}
      }),
      'unknown field': _ea({
        'manualRiskGuard': {'bogus': 1}
      }),
      'risk 0': _ea({
        'manualRiskGuard': {'riskPercent': 0}
      }),
      'risk 101': _ea({
        'manualRiskGuard': {'riskPercent': 101}
      }),
      'NaN': _ea({
        'manualTpGuard': {'pips': double.nan}
      }),
      'infinite': _ea({
        'manualTpGuard': {'money': double.infinity}
      }),
      'kill 100': _ea({
        'killSwitch': {'maxDrawdownPercent': 100}
      }),
      'wrong type': _ea({
        'manualRiskGuard': {'enabled': 'yes'}
      }),
      'bad mode': _ea({
        'manualTpGuard': {'mode': 'R'}
      }),
      'empty payload': _ea({}),
      'no id': {'command': 'SET_EA_CONFIG', 'payload': <String, Object?>{}},
      'not a map': 'x',
    };
    bad.forEach((name, json) {
      test(name, () => expect(_parse(json), isNull));
    });
  });

  test('risk tiers and gates', () {
    expect(
        _parse(_ea({
          'manualRiskGuard': {'enabled': true, 'riskPercent': 30}
        }))!
            .risk,
        ProposalRisk.elevated);
    expect(
        _parse(_ea({
          'manualTpGuard': {'enabled': true}
        }))!
            .risk,
        ProposalRisk.normal);
    expect(_parse(_ea({'killSwitch': {'maxDrawdownPercent': 0}}))!.disablesKillSwitch, isTrue);
    expect(_parse(_ea({'killSwitch': {'maxDrawdownPercent': 8}}))!.disablesKillSwitch, isFalse);
    expect(_parse({'id': 'x', 'command': 'ENABLE_AUTO_STRATEGY', 'payload': <String, Object?>{}})!.risk, ProposalRisk.elevated);
  });

  test('describe is built from the payload only', () {
    final p = _parse(_ea({
      'manualRiskGuard': {'enabled': true, 'riskPercent': 1}
    }))!;
    expect(p.describe(null), ['Auto SL: On · Risk 1 %']);
  });
}
