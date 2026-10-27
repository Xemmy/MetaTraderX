import '../../features/assistant/state/assistant_turn.dart';
import '../../features/dashboard/state/dashboard_state.dart';

/// Builds the redacted account snapshot sent alongside every AI Assistant
/// question (Q_ASSISTANT's `context` field -- vps_bridge/src/schemas/
/// qAssistant.schema.ts is the wire-level source of truth this must match
/// field-for-field). Pure function over [DashboardState], reusing the same
/// field reads the pre-set-question screen's now-retired pure functions
/// made -- this is the same data, now handed to the LLM instead of formatted
/// directly into a sentence.
///
/// Allow-listed by design, not "whatever DashboardState has": every field
/// below is named explicitly, so a future field added to DashboardState
/// never leaks into a prompt just by existing. Two things never appear here
/// because they were never on DashboardState in the first place --
/// [BridgeSettings.hmacSecret] and `authToken` live only in
/// core/settings/, nowhere near the account snapshot -- and one thing is
/// deliberately left out despite being available: the raw MT5 account id.
/// [DashboardState.brokerCompanyRaw] is useful context without being as
/// identifying, so that's what travels instead.
Map<String, dynamic> buildAssistantContext(DashboardState state) {
  final basket = state.basketStatus;
  final recommendation = state.strategyRecommendation;
  final regime = state.marketRegime;

  return {
    'balance': state.balance,
    'equity': state.equity,
    'currency': state.currency,
    'marginMode': state.marginMode,
    'brokerCompanyRaw': state.brokerCompanyRaw,
    'floatingPnl': basket?.accountFloatingPnl,
    'drawdownUsedPercent': recommendation?.risk.usedDrawdownPercent,
    'drawdownCeilingPercent':
        recommendation != null && recommendation.risk.ceilingKnown ? recommendation.risk.maxAccountDrawdownPercent : null,
    'positions': [
      if (basket != null)
        for (final position in basket.positions)
          // direction/volume/openPrice are nullable on the wire (an older
          // EA build can omit them) -- the schema requires all three, so a
          // position missing any of them is left out rather than sent as a
          // guess. Rare in practice.
          if (position.direction != null && position.volume != null && position.openPrice != null)
            {
              'symbol': position.symbol,
              'direction': position.direction!.wireValue,
              'volume': position.volume,
              'openPrice': position.openPrice,
              'floatingPnl': position.floatingPnl,
            },
    ],
    'exposure': [
      for (final entry in state.exposureBySymbol.values)
        {'symbol': entry.symbol, 'netVolume': entry.openLots},
    ],
    'regimes': [
      // Only ever the EA's chart-attached symbol -- DashboardState has no
      // per-watchlist-symbol regime map to draw more from (Phase 4's
      // per-symbol trend coverage lives in the EA/bridge, not surfaced here
      // as a queryable set yet).
      if (regime != null) {'symbol': regime.symbol, 'regime': regime.regime.wireValue},
    ],
    'rulesArmed': {
      // "Any entry exists" rather than filtering by a precise ACTIVE state:
      // this is advisory context for the model to reason over, not a gate,
      // and a rescue/cycle that exists at all is worth the assistant
      // knowing about regardless of its exact lifecycle state.
      'rescueActive': state.rescues.isNotEmpty,
      'basketTargetArmed': state.basketTargetEnabled,
      'profitCycleActive': state.profitCycles.isNotEmpty,
    },
  };
}

/// Mirrors qAssistant.schema.ts's ASSISTANT_HISTORY_MAX_TURNS and the
/// per-text caps on a `history` entry -- the bridge rejects a payload over
/// them outright, so this trims to fit rather than risk a refused question.
const int assistantHistoryMaxTurns = 6;
const int assistantHistoryMaxQuestionChars = 500;
const int assistantHistoryMaxAnswerChars = 2000;

/// Builds Q_ASSISTANT's `history`: the most recent *answered* turns, oldest
/// first, so a follow-up ("why?") has something to refer to. The bridge keeps
/// no conversation state, so the app replays what it already displays.
///
/// Failed and still-pending turns are skipped -- an error string is not
/// something the model said, and replaying it would mislead the next answer.
List<Map<String, String>> buildAssistantHistory(List<AssistantTurn> conversation) {
  final answered = [
    for (final turn in conversation)
      if (turn.question.isNotEmpty && (turn.answer?.isNotEmpty ?? false)) turn,
  ];
  final recent =
      answered.length > assistantHistoryMaxTurns ? answered.sublist(answered.length - assistantHistoryMaxTurns) : answered;
  return [
    for (final turn in recent)
      {
        'question': _truncate(turn.question, assistantHistoryMaxQuestionChars),
        'answer': _truncate(turn.answer!, assistantHistoryMaxAnswerChars),
      },
  ];
}

String _truncate(String text, int maxChars) => text.length <= maxChars ? text : text.substring(0, maxChars);
