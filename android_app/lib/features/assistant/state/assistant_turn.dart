import '../../../core/models/assistant_proposal.dart';

/// One question/answer round trip with the AI Assistant, kept in
/// [DashboardState.assistantConversation]. In-memory only, like the
/// pre-set-question screen it replaces -- not persisted across app
/// restarts, and not synced anywhere; a fresh session starts with an empty
/// conversation.
class AssistantTurn {
  const AssistantTurn({
    required this.question,
    required this.at,
    this.answer,
    this.error,
    this.toolsUsed = const [],
    this.proposals = const [],
  });

  final String question;
  final DateTime at;

  /// The bridge's ASSISTANT_RESPONSE text, once it arrives. Null while
  /// waiting (see [DashboardState.isAssistantResponding]) or if [error] is
  /// set instead -- the two are mutually exclusive by construction, never
  /// both non-null on the same turn.
  final String? answer;

  /// Plain-language failure text (already run through wire_labels.dart's
  /// humanGuardMessage, or a local "not connected" message) when the
  /// question couldn't be answered. Null while waiting or once [answer]
  /// has arrived.
  final String? error;

  /// The bridge's names for the read-only data lookups it made to produce
  /// [answer] (ASSISTANT_RESPONSE's `toolsUsed`), e.g. `get_trade_history_summary`.
  /// Empty when it answered from the snapshot alone, or while pending.
  final List<String> toolsUsed;

  /// Settings changes suggested for the trader to confirm (from the local
  /// parser or the bridge). Data only; the card widget renders them and only
  /// an explicit Apply + confirm sends anything.
  final List<AssistantProposal> proposals;

  bool get isPending => answer == null && error == null;

  AssistantTurn copyWith({String? answer, String? error, List<String>? toolsUsed, List<AssistantProposal>? proposals}) {
    return AssistantTurn(
      question: question,
      at: at,
      answer: answer ?? this.answer,
      error: error ?? this.error,
      toolsUsed: toolsUsed ?? this.toolsUsed,
      proposals: proposals ?? this.proposals,
    );
  }
}

/// Progress of one proposal's Apply, kept in [DashboardState.proposalOutcomes].
enum ProposalStatus { applying, applied, failed, timedOut, stale, dismissed }

class ProposalOutcome {
  const ProposalOutcome(this.status, [this.message]);
  final ProposalStatus status;

  /// Plain-language detail (e.g. the EA's clamp notes or a failure reason).
  final String? message;
}
