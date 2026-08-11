import 'dart:math' as math;

import '../../../core/models/market_regime.dart';
import '../../dashboard/state/dashboard_state.dart';

/// How an answer should be coloured. Kept as an enum rather than a [Color] so
/// these functions stay pure and widget-free -- the screen maps it onto
/// tokens.
enum AnswerTone { neutral, positive, negative, caution }

class AssistantAnswer {
  const AssistantAnswer({required this.text, this.tone = AnswerTone.neutral, this.detail});

  final String text;
  final AnswerTone tone;

  /// A secondary line, when there is something worth adding that would
  /// otherwise bloat the sentence.
  final String? detail;
}

/// One pre-set question the trader can tap.
enum AssistantQuery {
  drawdown('Where is my drawdown?'),
  costingMe('What is costing me most?'),
  regime('Is this market trending?'),
  exposure('What is my biggest exposure?'),
  standing('What rules are armed?');

  const AssistantQuery(this.label);

  final String label;
}

/// Answers the trader's pre-set questions from data the app has **already
/// received**.
///
/// Deliberately deterministic and entirely on-device: no model, no network
/// call, no new secret or endpoint. Every sentence below is a formatting of a
/// figure that arrived over the existing authenticated WebSocket, which is
/// what lets this ship without touching the HMAC trust boundary or CLAUDE.md's
/// no-invented-data rule.
///
/// It is also strictly **read-only**. Nothing here sends a command; it has no
/// access to one. That matches SmartAnalysisPanel's existing posture -- a
/// read/suggest surface that never trades on the trader's behalf.
///
/// Pure functions over [DashboardState] so every branch is unit-testable
/// without pumping a widget.
abstract final class AssistantAnswers {
  static AssistantAnswer answer(AssistantQuery query, DashboardState state) {
    return switch (query) {
      AssistantQuery.drawdown => _drawdown(state),
      AssistantQuery.costingMe => _costingMe(state),
      AssistantQuery.regime => _regime(state),
      AssistantQuery.exposure => _exposure(state),
      AssistantQuery.standing => _standing(state),
    };
  }

  /// Shown when the EA has not reported yet. Distinguishing "nothing is open"
  /// from "I have not heard anything" matters: the first is a fact about the
  /// account, the second is a fact about the connection, and conflating them
  /// is how a trader gets falsely reassured.
  static const _noReport = 'The EA has not reported yet, so I cannot say. '
      'Check the connection badge on the Dashboard.';

  static AssistantAnswer _drawdown(DashboardState state) {
    final recommendation = state.strategyRecommendation;
    if (recommendation == null) {
      return const AssistantAnswer(text: _noReport);
    }

    final risk = recommendation.risk;
    final used = risk.usedDrawdownPercent;
    final max = risk.maxAccountDrawdownPercent;
    if (used == null) {
      return AssistantAnswer(
        text: 'Your ceiling is ${_pct(max)} of the account. '
            'How much of it you have used has not come through yet.',
      );
    }

    // The bridge's own figure, not a local `max - used`: strategyRecommender
    // .ts clamps headroom at zero on purpose, and recomputing it here
    // reproduced the subtraction WITHOUT that clamp -- which printed
    // "leaving -3.2% of headroom" once usage passed the ceiling. Falls back
    // to the same clamped arithmetic only for an older bridge that omits the
    // field, never to the unclamped form.
    final remaining = risk.remainingDrawdownPercent ?? math.max(0.0, max - used);
    final proportion = max <= 0 ? 0.0 : used / max;
    final tone = proportion >= 0.75
        ? AnswerTone.negative
        : proportion >= 0.5
            ? AnswerTone.caution
            : AnswerTone.positive;

    // Past the ceiling is reachable, not a rounding artefact: since the
    // kill-switch began hedging rather than closing on trip, positions stay
    // open and floating loss keeps accruing beyond the limit. Saying
    // "leaving 0.0% of headroom" there would read as merely borderline, so
    // the overshoot is stated outright.
    final over = used - max;
    return AssistantAnswer(
      text: over > 0
          ? 'You have used ${_pct(used)} of your ${_pct(max)} ceiling — '
              'that is ${_pct(over)} past it, with no headroom left.'
          : 'You have used ${_pct(used)} of your ${_pct(max)} ceiling, '
              'leaving ${_pct(remaining)} of headroom.',
      tone: tone,
      detail: 'Measured against ${recommendation.symbol}. '
          'If the EA trips the hard limit it hedges rather than closing out.',
    );
  }

  static AssistantAnswer _costingMe(DashboardState state) {
    final basket = state.basketStatus;
    if (basket == null) return const AssistantAnswer(text: _noReport);

    // Every leg, managed and hand-opened -- "what is costing me" is a
    // question about the account, not about which positions the EA happens
    // to own.
    final losers = basket.positions.where((p) => p.floatingPnl < 0).toList()
      ..sort((a, b) => a.floatingPnl.compareTo(b.floatingPnl));

    if (losers.isEmpty) {
      return const AssistantAnswer(
        text: 'Nothing is underwater right now.',
        tone: AnswerTone.positive,
      );
    }

    final worst = losers.first;
    final total = losers.fold<double>(0, (sum, p) => sum + p.floatingPnl);

    // volume and direction are both optional on the wire (older EA builds
    // omit them). Describe the leg with whatever actually arrived rather
    // than printing "null lots".
    final leg = [
      if (worst.volume != null) _lots(worst.volume!),
      if (worst.direction != null) worst.direction!.name,
    ].join(' ');

    return AssistantAnswer(
      text: leg.isEmpty
          ? '${worst.symbol} is your worst, at ${_money(worst.floatingPnl)}.'
          : '${worst.symbol} is your worst, at ${_money(worst.floatingPnl)} on $leg.',
      tone: AnswerTone.negative,
      detail: losers.length == 1
          ? 'It is the only losing leg you have open.'
          : '${losers.length} legs are underwater, ${_money(total)} between them.',
    );
  }

  static AssistantAnswer _regime(DashboardState state) {
    final regime = state.marketRegime;
    if (regime == null) {
      return const AssistantAnswer(
        text: 'No regime reading has arrived yet. The EA sends one per symbol '
            'as it analyses the chart it is attached to.',
      );
    }

    final trending = regime.regime == MarketRegime.trending;
    final direction = switch (regime.direction) {
      RegimeDirection.up => ' upward',
      RegimeDirection.down => ' downward',
      RegimeDirection.flat => '',
      // Older EA builds sent no direction at all; saying nothing beats
      // guessing one.
      null => '',
    };

    return AssistantAnswer(
      text: trending
          ? '${regime.symbol} is trending$direction, with ADX at ${_one(regime.adx)}.'
          : '${regime.symbol} is ranging, with ADX at ${_one(regime.adx)}.',
      tone: trending ? AnswerTone.caution : AnswerTone.positive,
      detail: trending
          ? 'Grid deploys are blocked while a market trends -- a grid fades moves, '
              'and this one is not fading.'
          : 'This is the condition grid deploys are allowed in.',
    );
  }

  static AssistantAnswer _exposure(DashboardState state) {
    final exposure = state.exposureBySymbol.values.toList();
    if (exposure.isEmpty) {
      return const AssistantAnswer(text: 'No symbol has any exposure on it right now.');
    }

    exposure.sort((a, b) => b.activeRiskUsd.compareTo(a.activeRiskUsd));
    final top = exposure.first;
    final total = exposure.fold<double>(0, (sum, e) => sum + e.activeRiskUsd);
    final share = total <= 0 ? 0.0 : (top.activeRiskUsd / total) * 100;

    return AssistantAnswer(
      text: '${top.symbol}, carrying ${_money(top.activeRiskUsd)} of risk '
          'on ${_lots(top.openLots)} open.',
      tone: share >= 60 ? AnswerTone.caution : AnswerTone.neutral,
      detail: exposure.length == 1
          ? 'It is the only symbol you have exposure on.'
          : 'That is ${_pct(share)} of the ${_money(total)} you have at risk '
              'across ${exposure.length} symbols.',
    );
  }

  static AssistantAnswer _standing(DashboardState state) {
    final armed = <String>[
      if (state.globalBreakevenEnabled) 'Global Basket Breakeven',
      if (state.basketTargetEnabled)
        'Basket Target${state.basketTargetMoney == null ? '' : ' at ${_money(state.basketTargetMoney!)}'}',
      if (state.basketEquityTrailEnabled) 'Basket Equity Trail',
      if (state.timeExitEnabled)
        'Time Exit${state.timeExitMaxMinutes == null ? '' : ' after ${state.timeExitMaxMinutes} min'}',
      if (state.autoStrategyActive) 'Auto-Strategy',
    ];

    if (armed.isEmpty) {
      return const AssistantAnswer(
        text: 'No standing rules are armed. Nothing will close or open a position '
            'on its own.',
      );
    }

    return AssistantAnswer(
      text: armed.length == 1
          ? '${armed.single} is armed.'
          : '${armed.length} rules are armed: ${armed.join(', ')}.',
      tone: AnswerTone.caution,
      detail: 'These act without asking you first. Dashboard and Positions have the switches.',
    );
  }

  static String _pct(double v) => '${v.toStringAsFixed(1)}%';
  static String _one(double v) => v.toStringAsFixed(1);
  static String _lots(double v) => '${v.toStringAsFixed(2)} lots';

  /// Unsigned, because the surrounding sentence always says which way it
  /// goes ("costing me", "of risk"). A bare "-186.60" inside "your worst is
  /// -186.60" reads as a double negative.
  static String _money(double v) => v.abs().toStringAsFixed(2);
}
