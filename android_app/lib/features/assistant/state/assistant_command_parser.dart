import '../../../core/models/assistant_proposal.dart';
import '../../../core/models/ea_config.dart';

/// Result of [parseSettingsCommand].
sealed class ParseResult {
  const ParseResult();
}

/// A recognised command: show [proposal] as a confirm card under [replyText].
class ParsedProposal extends ParseResult {
  const ParsedProposal(this.proposal, this.replyText);
  final AssistantProposal proposal;
  final String replyText;
}

/// Recognised, but answered with text only (explanation, bounds, "waiting").
class ParsedReply extends ParseResult {
  const ParsedReply(this.text);
  final String text;
}

/// Not a settings command: hand the question to the AI as usual.
class ParseNoMatch extends ParseResult {
  const ParseNoMatch();
}

const _n = r'(\d+(?:\.\d+)?)';
const _waiting = "I'm waiting for the EA's settings — try again in a moment.";
const _applyNote = 'Nothing happens until you tap Apply and confirm.';

/// Strict, whole-input grammar for short settings commands ("auto sl 1%").
/// Pure: no I/O, never sends anything. Anything not matching exactly returns
/// [ParseNoMatch]. Never guesses a value: a bare `auto sl` needs the EA's
/// current settings, otherwise it replies that it is waiting for them.
ParseResult parseSettingsCommand(
  String text,
  EaConfigPayload? current, {
  required String? accountId,
  required DateTime now,
}) {
  final t = text.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ').replaceAll(RegExp(r'[.!]+$'), '');

  ParseResult propose(ProposalCommand c, Map<String, Object?> payload, String what) => ParsedProposal(
        AssistantProposal(
          id: 'local-${now.microsecondsSinceEpoch}',
          command: c,
          payload: payload,
          accountId: accountId,
          createdAt: now,
          source: ProposalSource.local,
        ),
        'Here is the change to $what. $_applyNote',
      );

  ParseResult ea(String group, Map<String, Object?> fields, String what) =>
      propose(ProposalCommand.setEaConfig, {group: fields}, what);

  bool onOff(String? s) => s == 'on';

  // ---- Auto SL --------------------------------------------------------
  if (t == 'auto sl' || t == 'auto sl on') {
    final cur = current?.manualRiskGuardEffective;
    if (cur == null) return const ParsedReply(_waiting);
    if (cur.enabled) return ParsedReply('Auto SL is already on at ${_fmt(cur.riskPercent)} %.');
    return ea('manualRiskGuard', {'enabled': true}, 'turn Auto SL on at ${_fmt(cur.riskPercent)} %');
  }
  if (t == 'auto sl off') return ea('manualRiskGuard', {'enabled': false}, 'turn Auto SL off');
  var m = RegExp('^auto sl $_n ?(?:%|percent|pct)\$').firstMatch(t);
  if (m != null) {
    final v = double.parse(m.group(1)!);
    if (v <= 0 || v > 100) return const ParsedReply('Auto SL risk must be above 0 and at most 100 % of balance.');
    final b = current?.manualRiskGuardBounds['riskPercent'];
    if (b != null && (v < b.min || v > b.max)) {
      return ParsedReply('The EA accepts Auto SL between ${_fmt(b.min)} % and ${_fmt(b.max)} %.');
    }
    return ea('manualRiskGuard', {'enabled': true, 'riskPercent': v}, 'turn Auto SL on at ${_fmt(v)} %');
  }
  if (RegExp('^auto sl $_n ?pips?\$').hasMatch(t)) {
    return const ParsedReply(
      'Auto SL works as a percent of your balance per symbol and side (for example "auto sl 1%"), '
      'not as a distance in pips.',
    );
  }
  m = RegExp(r'^auto sl virtual (on|off)$').firstMatch(t);
  if (m != null) {
    return ea('manualRiskGuard', {'virtual': onOff(m.group(1))}, 'switch virtual Auto SL ${m.group(1)}');
  }

  // ---- Auto TP --------------------------------------------------------
  if (t == 'auto tp' || t == 'auto tp on') {
    final cur = current?.manualTpGuardEffective;
    if (cur == null) return const ParsedReply(_waiting);
    if (cur.enabled) return const ParsedReply('Auto TP is already on.');
    return ea('manualTpGuard', {'enabled': true}, 'turn Auto TP on');
  }
  if (t == 'auto tp off') return ea('manualTpGuard', {'enabled': false}, 'turn Auto TP off');
  m = RegExp('^auto tp $_n ?pips?\$').firstMatch(t);
  if (m != null) {
    final v = double.parse(m.group(1)!);
    if (v <= 0) return const ParsedReply('Auto TP pips must be above 0.');
    return ea('manualTpGuard', {'enabled': true, 'mode': 'PIPS', 'pips': v}, 'set Auto TP to ${_fmt(v)} pips');
  }
  m = RegExp('^auto tp (?:\\\$ ?$_n|$_n ?(?:usd|\\\$)|money $_n)\$').firstMatch(t);
  if (m != null) {
    final v = double.parse((m.group(1) ?? m.group(2) ?? m.group(3))!);
    if (v <= 0) return const ParsedReply('Auto TP money must be above 0.');
    return ea('manualTpGuard', {'enabled': true, 'mode': 'MONEY', 'money': v}, 'set Auto TP to ${_fmt(v)} (account currency)');
  }
  m = RegExp(r'^auto tp virtual (on|off)$').firstMatch(t);
  if (m != null) {
    return ea('manualTpGuard', {'virtual': onOff(m.group(1))}, 'switch virtual Auto TP ${m.group(1)}');
  }

  // ---- Kill switch ----------------------------------------------------
  if (t == 'kill switch off') {
    return ea('killSwitch', {'maxDrawdownPercent': 0}, 'turn the kill switch off (you will have to type DISABLE)');
  }
  m = RegExp('^kill switch $_n ?(?:%|percent|pct)\$').firstMatch(t);
  if (m != null) {
    final v = double.parse(m.group(1)!);
    if (v < 1 || v > 99) {
      return const ParsedReply('The kill switch ceiling must be between 1 % and 99 % (or "kill switch off").');
    }
    return ea('killSwitch', {'maxDrawdownPercent': v}, 'set the kill switch to ${_fmt(v)} %');
  }

  // ---- Breakeven / trail / auto strategy --------------------------------
  m = RegExp(r'^breakeven (on|off)$').firstMatch(t);
  if (m != null) {
    return propose(ProposalCommand.setGlobalBreakeven, {'enabled': onOff(m.group(1))},
        'turn global breakeven ${m.group(1)}');
  }
  m = RegExp(r'^trail (on|off)$').firstMatch(t);
  if (m != null) {
    return propose(ProposalCommand.setGlobalBreakevenTrail, {'enabled': onOff(m.group(1))},
        'turn the breakeven trail ${m.group(1)}');
  }
  m = RegExp('^trail $_n ?pips?\$').firstMatch(t);
  if (m != null) {
    final v = double.parse(m.group(1)!);
    if (v <= 0) return const ParsedReply('Trail step pips must be above 0.');
    return propose(ProposalCommand.setGlobalBreakevenTrail, {'enabled': true, 'stepPips': v},
        'trail in ${_fmt(v)}-pip steps');
  }
  m = RegExp(r'^auto strategy (on|off)$').firstMatch(t);
  if (m != null) {
    final on = m.group(1) == 'on';
    return propose(
        on ? ProposalCommand.enableAutoStrategy : ProposalCommand.disableAutoStrategy, const {}, 'turn the auto strategy ${m.group(1)}');
  }

  return const ParseNoMatch();
}

String _fmt(num v) => v == v.roundToDouble() ? v.toInt().toString() : v.toString();
