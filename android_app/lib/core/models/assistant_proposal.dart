import 'ea_config.dart';
import 'set_ea_config.dart';

/// Where a proposal came from: the on-device strict command parser, or the
/// bridge's `propose_settings_change` tool (ASSISTANT_RESPONSE `proposals`).
enum ProposalSource { local, bridge }

/// How carefully the confirm step must treat a proposal.
enum ProposalRisk {
  normal,

  /// Writes SLs / closes things / lets the EA trade -- the card says so.
  elevated,
}

/// The wire commands this app can apply from a proposal. A subset of the
/// bridge's ASSISTANT_PROPOSAL_COMMANDS: anything else is DROPPED, never shown,
/// because a card the app cannot apply faithfully is worse than no card.
enum ProposalCommand {
  setEaConfig('SET_EA_CONFIG'),
  setGlobalBreakeven('SET_GLOBAL_BREAKEVEN'),
  setGlobalBreakevenTrail('SET_GLOBAL_BREAKEVEN_TRAIL'),
  enableAutoStrategy('ENABLE_AUTO_STRATEGY'),
  disableAutoStrategy('DISABLE_AUTO_STRATEGY');

  const ProposalCommand(this.wire);
  final String wire;

  static ProposalCommand? fromWire(Object? v) {
    for (final c in values) {
      if (c.wire == v) return c;
    }
    return null;
  }
}

/// Fields of SET_EA_CONFIG the app accepts per group (strict allow-list).
const Map<String, Set<String>> kProposalEaConfigFields = {
  'manualRiskGuard': {'enabled', 'riskPercent', 'virtual'},
  'manualTpGuard': {'enabled', 'mode', 'pips', 'money', 'virtual'},
  'killSwitch': {'maxDrawdownPercent', 'preferHedgeOnTrip'},
};

/// One suggested settings change. Pure data: constructing or parsing one sends
/// nothing. The card renders it from [payload] (never from model prose) and
/// only the trader's Apply + confirm can turn it into a signed command.
class AssistantProposal {
  const AssistantProposal({
    required this.id,
    required this.command,
    required this.payload,
    required this.accountId,
    required this.createdAt,
    required this.source,
  });

  final String id;
  final ProposalCommand command;
  final Map<String, Object?> payload;
  final String? accountId;
  final DateTime createdAt;
  final ProposalSource source;

  /// Strict parse. Returns null (proposal dropped) for an unknown command, an
  /// unknown group/field, a wrong type, or a non-finite / out-of-range number.
  static AssistantProposal? fromJson(
    Object? json, {
    required String? accountId,
    required DateTime now,
    ProposalSource source = ProposalSource.bridge,
  }) {
    if (json is! Map) return null;
    final id = json['id'];
    final command = ProposalCommand.fromWire(json['command']);
    final rawPayload = json['payload'];
    if (id is! String || id.isEmpty || command == null || rawPayload is! Map) return null;
    final payload = <String, Object?>{};
    for (final e in rawPayload.entries) {
      if (e.key is! String) return null;
      payload[e.key as String] = e.value;
    }
    payload.remove('requestId');
    if (!_validPayload(command, payload)) return null;
    return AssistantProposal(
      id: id,
      command: command,
      payload: payload,
      accountId: accountId,
      createdAt: now,
      source: source,
    );
  }

  static bool _finite(Object? v) => v is num && v.isFinite;

  static bool _validPayload(ProposalCommand command, Map<String, Object?> p) {
    switch (command) {
      case ProposalCommand.enableAutoStrategy:
      case ProposalCommand.disableAutoStrategy:
        return p.isEmpty;
      case ProposalCommand.setGlobalBreakeven:
        return p.length == 1 && p['enabled'] is bool;
      case ProposalCommand.setGlobalBreakevenTrail:
        if (p['enabled'] is! bool) return false;
        if (p.keys.any((k) => k != 'enabled' && k != 'stepPips')) return false;
        final step = p['stepPips'];
        return step == null || (_finite(step) && (step as num) > 0);
      case ProposalCommand.setEaConfig:
        if (p.isEmpty) return false;
        for (final e in p.entries) {
          final allowed = kProposalEaConfigFields[e.key];
          final group = e.value;
          if (allowed == null || group is! Map || group.isEmpty) return false;
          for (final f in group.entries) {
            if (!allowed.contains(f.key) || !_validEaField(e.key, f.key as String, f.value)) return false;
          }
        }
        return true;
    }
  }

  static bool _validEaField(String group, String field, Object? v) {
    switch ('$group.$field') {
      case 'manualRiskGuard.riskPercent':
        return _finite(v) && (v as num) > 0 && v <= 100;
      case 'manualTpGuard.pips':
      case 'manualTpGuard.money':
        return _finite(v) && (v as num) > 0;
      case 'manualTpGuard.mode':
        return v == 'PIPS' || v == 'MONEY';
      case 'killSwitch.maxDrawdownPercent':
        return _finite(v) && (v as num) >= 0 && v <= 99;
      default:
        return v is bool; // enabled / virtual / preferHedgeOnTrip
    }
  }

  Map<String, Object?> _group(String name) => Map<String, Object?>.from((payload[name] as Map?) ?? const {});

  /// The typed payload for SET_EA_CONFIG, carrying [requestId] so the EA's
  /// EA_CONFIG echo settles this exact write. Null for other commands.
  SetEaConfigPayload? toSetEaConfigPayload(String requestId) {
    if (command != ProposalCommand.setEaConfig) return null;
    final risk = _group('manualRiskGuard');
    final tp = _group('manualTpGuard');
    final ks = _group('killSwitch');
    ManualTpMode? mode;
    if (tp['mode'] != null) {
      mode = tp['mode'] == 'MONEY' ? ManualTpMode.money : ManualTpMode.pips;
    }
    return SetEaConfigPayload(
      requestId: requestId,
      manualRiskGuardEnabled: risk['enabled'] as bool?,
      manualRiskGuardPercent: (risk['riskPercent'] as num?)?.toDouble(),
      manualRiskGuardVirtual: risk['virtual'] as bool?,
      manualTpGuardEnabled: tp['enabled'] as bool?,
      manualTpGuardMode: mode,
      manualTpGuardPips: (tp['pips'] as num?)?.toDouble(),
      manualTpGuardMoney: (tp['money'] as num?)?.toDouble(),
      manualTpGuardVirtual: tp['virtual'] as bool?,
      maxDrawdownPercent: (ks['maxDrawdownPercent'] as num?)?.toDouble(),
      preferHedgeOnTrip: ks['preferHedgeOnTrip'] as bool?,
    );
  }

  /// Auto SL being switched on writes stop-losses immediately and can stop out
  /// an over-budget group, so it is elevated; so is anything that lets the EA
  /// open trades on its own.
  ProposalRisk get risk {
    if (command == ProposalCommand.enableAutoStrategy) return ProposalRisk.elevated;
    if (command == ProposalCommand.setEaConfig && _group('manualRiskGuard')['enabled'] == true) {
      return ProposalRisk.elevated;
    }
    return ProposalRisk.normal;
  }

  /// Auto SL above this percent needs an explicit "I understand" tick.
  double? get riskPercentToConfirm => (_group('manualRiskGuard')['riskPercent'] as num?)?.toDouble();

  /// True when this turns the kill switch off (typed DISABLE required).
  bool get disablesKillSwitch => _group('killSwitch')['maxDrawdownPercent'] == 0;

  /// Plain-language "Setting: old -> new" lines, built from the payload and the
  /// EA's current values -- never from model text.
  List<String> describe(EaConfigPayload? current) {
    switch (command) {
      case ProposalCommand.enableAutoStrategy:
        return ['Auto strategy: turn ON (lets the EA open trades on its own)'];
      case ProposalCommand.disableAutoStrategy:
        return ['Auto strategy: turn OFF'];
      case ProposalCommand.setGlobalBreakeven:
        return ['Global breakeven: ${_onOff(payload['enabled'] as bool)}'];
      case ProposalCommand.setGlobalBreakevenTrail:
        final step = payload['stepPips'];
        return ['Trail past breakeven: ${_onOff(payload['enabled'] as bool)}${step != null ? ' · step ${_num(step as num)} pips' : ''}'];
      case ProposalCommand.setEaConfig:
        return _describeEaConfig(current);
    }
  }

  List<String> _describeEaConfig(EaConfigPayload? c) {
    final lines = <String>[];
    final risk = _group('manualRiskGuard');
    if (risk.isNotEmpty) {
      final cur = c?.manualRiskGuardEffective;
      final parts = <String>[];
      if (risk['enabled'] != null) parts.add(_change(cur == null ? null : _onOff(cur.enabled), _onOff(risk['enabled'] as bool)));
      if (risk['riskPercent'] != null) {
        parts.add('Risk ${_change(cur == null ? null : '${_num(cur.riskPercent)} %', '${_num(risk['riskPercent'] as num)} %')}');
      }
      if (risk['virtual'] != null) parts.add('Virtual ${_onOff(risk['virtual'] as bool)}');
      lines.add('Auto SL: ${parts.join(' · ')}');
    }
    final tp = _group('manualTpGuard');
    if (tp.isNotEmpty) {
      final cur = c?.manualTpGuardEffective;
      final parts = <String>[];
      if (tp['enabled'] != null) parts.add(_change(cur == null ? null : _onOff(cur.enabled), _onOff(tp['enabled'] as bool)));
      if (tp['mode'] != null) parts.add('Mode ${tp['mode'] == 'MONEY' ? 'money' : 'pips'}');
      if (tp['pips'] != null) parts.add('${_change(cur == null ? null : _num(cur.pips), _num(tp['pips'] as num))} pips');
      if (tp['money'] != null) parts.add('Money ${_change(cur == null ? null : _num(cur.money), _num(tp['money'] as num))}');
      if (tp['virtual'] != null) parts.add('Virtual ${_onOff(tp['virtual'] as bool)}');
      lines.add('Auto TP: ${parts.join(' · ')}');
    }
    final ks = _group('killSwitch');
    if (ks.isNotEmpty) {
      final cur = c?.killSwitchEffective;
      final parts = <String>[];
      if (ks['maxDrawdownPercent'] != null) {
        final next = (ks['maxDrawdownPercent'] as num);
        parts.add(_change(
          cur == null ? null : (cur.disabled ? 'Off' : '${_num(cur.maxDrawdownPercent)} %'),
          next == 0 ? 'Off' : '${_num(next)} %',
        ));
      }
      if (ks['preferHedgeOnTrip'] != null) parts.add('Hedge on trip ${_onOff(ks['preferHedgeOnTrip'] as bool)}');
      lines.add('Kill switch: ${parts.join(' · ')}');
    }
    return lines;
  }

  static String _onOff(bool v) => v ? 'On' : 'Off';
  static String _num(num v) => v == v.roundToDouble() ? v.toInt().toString() : v.toString();
  static String _change(String? from, String to) => from == null ? to : '$from → $to';
}
