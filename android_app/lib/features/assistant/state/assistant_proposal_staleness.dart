import '../../../core/models/assistant_proposal.dart';
import 'assistant_turn.dart';

/// How long a proposal stays applicable. Settings move; an old card must not
/// be applied blind.
const Duration kProposalMaxAge = Duration(minutes: 5);

/// True when Apply must be disabled: wrong account selected, too old, EA/bridge
/// not connected, or a newer proposal for the same setting exists.
bool assistantProposalIsStale(
  AssistantProposal p, {
  required String? selectedAccountId,
  required bool connected,
  required List<AssistantTurn> conversation,
  required DateTime now,
}) {
  if (!connected) return true;
  if (p.accountId != selectedAccountId) return true;
  if (now.difference(p.createdAt) > kProposalMaxAge) return true;
  final mine = _settingKeys(p);
  for (final turn in conversation) {
    for (final other in turn.proposals) {
      if (other.id == p.id || !other.createdAt.isAfter(p.createdAt)) continue;
      if (_settingKeys(other).any(mine.contains)) return true;
    }
  }
  return false;
}

Set<String> _settingKeys(AssistantProposal p) =>
    p.command == ProposalCommand.setEaConfig ? p.payload.keys.toSet() : {p.command.wire};
