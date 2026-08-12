/// One question/answer round trip with the AI Assistant, kept in
/// [DashboardState.assistantConversation]. In-memory only, like the
/// pre-set-question screen it replaces -- not persisted across app
/// restarts, and not synced anywhere; a fresh session starts with an empty
/// conversation.
class AssistantTurn {
  const AssistantTurn({required this.question, required this.at, this.answer, this.error});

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

  bool get isPending => answer == null && error == null;

  AssistantTurn copyWith({String? answer, String? error}) {
    return AssistantTurn(question: question, at: at, answer: answer ?? this.answer, error: error ?? this.error);
  }
}
