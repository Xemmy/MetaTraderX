import 'package:android_app/core/models/assistant_proposal.dart';
import 'package:android_app/core/models/ea_config.dart';
import 'package:android_app/features/assistant/state/assistant_command_parser.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _values() => {
      'maxConcurrent': 1000,
      'defaultHedgeRatio': 1.0,
      'defaultHedgeSlDistance': 15.0,
      'defaultHarvest': 25.0,
      'rehedgeUsd': 7.5,
      'maxCyclesCeiling': 10,
      'maxHedgesCeiling': 12,
      'maxLossMoney': 50,
      'maxMarginFraction': 0.5,
      'minSlSpreadMult': 5.0,
      'submitTimeoutMs': 10000,
      'closeTimeoutSec': 60,
      'maxFailedSubmits': 3,
      'magicOffset': 1700000,
      'adoptForeignMagic': false,
    };

EaConfigPayload _config({bool slOn = false, bool tpOn = false}) => EaConfigPayload.fromJson({
      'rescue': {'effective': _values(), 'seed': _values()},
      'manualRiskGuard': {
        'effective': {'enabled': slOn, 'riskPercent': 2.0},
        'seed': {'enabled': slOn, 'riskPercent': 2.0},
      },
      'manualTpGuard': {
        'effective': {'enabled': tpOn, 'mode': 'PIPS', 'pips': 30.0, 'money': 20.0},
        'seed': {'enabled': tpOn, 'mode': 'PIPS', 'pips': 30.0, 'money': 20.0},
      },
      'persisted': true,
      'timestamp': 1,
    })!;

ParseResult _p(String text, [EaConfigPayload? cfg]) =>
    parseSettingsCommand(text, cfg, accountId: 'acc', now: DateTime(2026, 11, 8));

Map<String, Object?> _payload(ParseResult r) => (r as ParsedProposal).proposal.payload;

void main() {
  test('fixture parses its guard groups', () {
    final c = _config();
    expect(c.manualRiskGuardEffective?.riskPercent, 2.0);
    expect(c.manualTpGuardEffective?.pips, 30.0);
  });

  group('Auto SL', () {
    test('auto sl N% turns it on at that percent', () {
      for (final t in ['auto sl 1%', 'AUTO SL 1 %', 'auto sl 1 percent', 'auto sl 1%.']) {
        final r = _p(t);
        expect(r, isA<ParsedProposal>(), reason: t);
        expect(_payload(r), {
          'manualRiskGuard': {'enabled': true, 'riskPercent': 1.0}
        });
      }
    });

    test('bare auto sl keeps the current percent; already on replies; waiting without config', () {
      expect(_payload(_p('auto sl', _config())), {
        'manualRiskGuard': {'enabled': true}
      });
      expect((_p('auto sl', _config(slOn: true)) as ParsedReply).text, contains('already on'));
      expect((_p('auto sl') as ParsedReply).text, contains('waiting'));
    });

    test('off and virtual', () {
      expect(_payload(_p('auto sl off')), {
        'manualRiskGuard': {'enabled': false}
      });
      expect(_payload(_p('auto sl virtual on')), {
        'manualRiskGuard': {'virtual': true}
      });
    });

    test('pips is explained, not proposed', () {
      expect((_p('auto sl 20 pips') as ParsedReply).text, contains('percent of your balance'));
    });

    test('out of bounds replies with the bounds', () {
      expect(_p('auto sl 0%'), isA<ParsedReply>());
      expect(_p('auto sl 101%'), isA<ParsedReply>());
    });
  });

  group('Auto TP', () {
    test('pips and money', () {
      expect(_payload(_p('auto tp 30 pips')), {
        'manualTpGuard': {'enabled': true, 'mode': 'PIPS', 'pips': 30.0}
      });
      for (final t in ['auto tp \$25', 'auto tp 25 usd', 'auto tp money 25']) {
        expect(_payload(_p(t)), {
          'manualTpGuard': {'enabled': true, 'mode': 'MONEY', 'money': 25.0}
        }, reason: t);
      }
    });

    test('on/off/virtual', () {
      expect(_payload(_p('auto tp', _config())), {
        'manualTpGuard': {'enabled': true}
      });
      expect(_payload(_p('auto tp off')), {
        'manualTpGuard': {'enabled': false}
      });
      expect(_payload(_p('auto tp virtual off')), {
        'manualTpGuard': {'virtual': false}
      });
    });
  });

  group('Others', () {
    test('kill switch', () {
      expect(_payload(_p('kill switch 8%')), {
        'killSwitch': {'maxDrawdownPercent': 8.0}
      });
      expect(_payload(_p('kill switch off')), {
        'killSwitch': {'maxDrawdownPercent': 0}
      });
      expect(_p('kill switch 0%'), isA<ParsedReply>());
      expect(_p('kill switch 100%'), isA<ParsedReply>());
    });

    test('breakeven, trail, auto strategy', () {
      expect((_p('breakeven on') as ParsedProposal).proposal.command, ProposalCommand.setGlobalBreakeven);
      expect(_payload(_p('trail off')), {'enabled': false});
      expect(_payload(_p('trail 5 pips')), {'enabled': true, 'stepPips': 5.0});
      expect((_p('auto strategy on') as ParsedProposal).proposal.command, ProposalCommand.enableAutoStrategy);
      expect((_p('auto strategy off') as ParsedProposal).proposal.command, ProposalCommand.disableAutoStrategy);
    });
  });

  test('anything else is NoMatch (goes to the AI)', () {
    for (final t in ['', 'hello', 'auto sl 1', 'please auto sl 1%', 'auto sl 1% now', 'what is my drawdown?']) {
      expect(_p(t), isA<ParseNoMatch>(), reason: t);
    }
  });

  test('every local proposal passes the strict model validation', () {
    for (final t in ['auto sl 1%', 'auto tp 30 pips', 'kill switch off', 'breakeven off', 'trail 5 pips', 'auto strategy on']) {
      final p = (_p(t) as ParsedProposal).proposal;
      expect(
        AssistantProposal.fromJson({'id': p.id, 'command': p.command.wire, 'payload': p.payload},
            accountId: 'acc', now: DateTime(2026)),
        isNotNull,
        reason: t,
      );
    }
  });
}
