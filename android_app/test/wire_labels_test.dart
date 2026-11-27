import 'package:android_app/core/utils/wire_labels.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('humanAckLabel', () {
    test('maps a known ackType to a plain past-tense phrase', () {
      expect(humanAckLabel('NUKE_ALL'), 'Closed everything');
      expect(humanAckLabel('CLOSE_ALL'), 'All positions closed');
    });

    test('falls back to "Order accepted" when ackType is null', () {
      expect(humanAckLabel(null), 'Order accepted');
    });

    test('deny-list: an unmapped ackType still reads as a sentence, never a bare token', () {
      final label = humanAckLabel('SOME_NEW_COMMAND');
      expect(label, 'Some new command accepted');
      expect(label, isNot(contains('_')));
    });

    test('every mapped ackType label reads as a sentence, not a wire token', () {
      const knownAckTypes = [
        'EXECUTE_ORDER',
        'CLOSE_POSITION',
        'SET_GLOBAL_BREAKEVEN',
        'DEPLOY_STRATEGY_X',
        'DEPLOY_STRATEGY_Z_VWAP',
        'DEPLOY_STRATEGY_N_NIGHT_SCALP',
        'DEPLOY_STRATEGY_S_SWING',
        'DEPLOY_TRADE_ZONE',
        'PAUSE_TRADE_ZONE',
        'RESUME_TRADE_ZONE',
        'REMOVE_TRADE_ZONE',
        'STOP_STRATEGY_DEPLOY',
        'CANCEL_PENDINGS',
        'CLOSE_ALL',
        'NUKE_ALL',
        'REVERSE_ALL',
        'PANIC_BREAKEVEN',
        'SET_BASKET_TARGET',
        'SET_BASKET_EQUITY_TRAIL',
        'SET_SYMBOL_BREAKEVEN_CLOSE',
        'SET_SYMBOL_BREAKEVEN_LOCK',
        'SCALE_OUT',
        'REDUCE_POSITION',
        'CLOSE_POSITIONS',
        'RESCUE_HEDGE',
        'SET_TIME_EXIT_RULE',
        'MODIFY_SL_TP',
        'MODIFY_GRID',
        'SET_RUNNER_ISOLATION',
        'SET_GRID_RUN_MODE',
        'RESET_ZONE',
        'RESET_SAFETY_LOCKOUT',
        'ACTIVATE_DORMANT_GRID',
        'ENABLE_AUTO_STRATEGY',
        'DISABLE_AUTO_STRATEGY',
        'SET_EA_CONFIG',
        'START_PROFIT_CYCLE',
        'STOP_PROFIT_CYCLE',
      ];
      for (final type in knownAckTypes) {
        expect(humanAckLabel(type), isNot(contains('_')), reason: '$type leaked a raw wire token');
      }
    });
  });

  group('humanGuardMessage', () {
    test('prefixes a plain label onto the bridge-supplied detail', () {
      expect(
        humanGuardMessage('DRAWDOWN_LIMIT_EXCEEDED', 'Floating drawdown 22.00% exceeds the maximum allowed 20%'),
        'Blocked by the drawdown limit: Floating drawdown 22.00% exceeds the maximum allowed 20%',
      );
    });

    test('falls back to just the label when a known code has no detail', () {
      expect(humanGuardMessage('TERMINAL_NOT_CONNECTED', null), 'Not delivered -- terminal offline');
      expect(humanGuardMessage('TERMINAL_NOT_CONNECTED', ''), 'Not delivered -- terminal offline');
    });

    test('an unmapped code with a detail shows the detail as-is, not the raw code', () {
      expect(humanGuardMessage('SOME_NEW_GUARD', 'a plain sentence from a future guard'), 'a plain sentence from a future guard');
    });

    test('deny-list: an unmapped code with no detail still reads as a sentence, never a bare token', () {
      final message = humanGuardMessage('SOME_NEW_GUARD', null);
      expect(message, 'Some new guard');
      expect(message, isNot(contains('_')));
    });

    test('every mapped guard code carries no underscore in its own label', () {
      const knownCodes = [
        'ACCOUNT_NOT_AUTHORIZED',
        'DRAWDOWN_LIMIT_EXCEEDED',
        'DAILY_LOSS_LIMIT_EXCEEDED',
        'MARKET_REGIME_TRENDING',
        'GRID_RISK_EXCEEDED',
        'MARGIN_REQUIREMENT_EXCEEDED',
        'ZVWAP_CONSECUTIVE_LOSS_LIMIT',
        'TREND_REGIME_BLOCKED',
        'SLIPPAGE_EXCEEDED',
        'TERMINAL_NOT_CONNECTED',
        'SYMBOL_NOT_AVAILABLE',
        'INVALID_JSON',
        'INVALID_ENVELOPE',
        'REPLAY_DETECTED',
        'SIGNATURE_INVALID',
        'INVALID_PAYLOAD',
      ];
      for (final code in knownCodes) {
        expect(humanGuardMessage(code, null), isNot(contains('_')), reason: '$code leaked a raw wire token');
      }
    });
  });
}
