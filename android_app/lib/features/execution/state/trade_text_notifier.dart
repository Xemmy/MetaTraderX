import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/bridge_inbound_message.dart';
import '../../../core/models/message_type.dart';
import '../../../core/models/trade_intent.dart';
import '../../../core/network/websocket_service.dart';
import '../../../core/utils/trade_text_planner.dart';
import '../../../core/utils/wire_labels.dart';
import '../../dashboard/state/dashboard_notifier.dart';

/// Outcome of one confirmed leg's DEPLOY_STRATEGY_X send, tracked by the
/// original [TradeIntentPayload.trades] index so the card can show "some
/// filled, some rejected" rather than one all-or-nothing result --
/// docs/TEXT_TO_TRADES_PLAN.md: "a batch is N independent deploys, and some
/// can be rejected while others fill."
class TradeTextConfirmResult {
  const TradeTextConfirmResult({required this.deployId, this.rejected, this.rejectionMessage});

  final String deployId;

  /// Null while awaiting the bridge's ACK/ERROR for this deployId; true/false
  /// once it answers. A grid that fills produces no explicit success signal
  /// beyond the ACK -- its legs then show up on the Positions tab like any
  /// other deploy, same as the Grid form's own submit flow.
  final bool? rejected;
  final String? rejectionMessage;

  TradeTextConfirmResult copyWith({bool? rejected, String? rejectionMessage}) => TradeTextConfirmResult(
        deployId: deployId,
        rejected: rejected ?? this.rejected,
        rejectionMessage: rejectionMessage ?? this.rejectionMessage,
      );
}

class TradeTextState {
  const TradeTextState({this.parsing = false, this.parseError, this.intent, this.confirmResults = const {}});

  final bool parsing;
  final String? parseError;
  final TradeIntentPayload? intent;

  /// Keyed by [TradeIntentPayload.trades] index.
  final Map<int, TradeTextConfirmResult> confirmResults;

  bool get hasIntent => intent != null;

  TradeTextState copyWith({Map<int, TradeTextConfirmResult>? confirmResults}) => TradeTextState(
        parsing: parsing,
        parseError: parseError,
        intent: intent,
        confirmResults: confirmResults ?? this.confirmResults,
      );
}

/// Drives the Text-to-Trades flow end to end: sends PARSE_TRADE_TEXT, holds
/// the parsed [TradeIntentPayload] once it arrives, and -- on the trader's
/// confirmation -- sends one signed DEPLOY_STRATEGY_X per ready leg via
/// [DashboardNotifier.deployStrategyXGrid], reusing its existing send/track
/// machinery rather than duplicating it (docs/TEXT_TO_TRADES_PLAN.md's
/// "What already exists -- reuse, do not rewrite").
///
/// Deliberately does NOT own the resolution/sizing math -- that lives in
/// core/utils/trade_text_planner.dart as a pure function the confirmation
/// card calls fresh on every build, so a live price/ATR arriving updates the
/// card with no separate "recompute" step here to forget.
///
/// Buffered (v1), same as [DashboardNotifier.askAssistant]: at most one
/// parse is ever in flight, enforced by the UI disabling the send control
/// while [TradeTextState.parsing] is true, not by a request id here --
/// PARSE_TRADE_TEXT/TRADE_INTENT carry none, mirroring Q_ASSISTANT/
/// ASSISTANT_RESPONSE exactly.
class TradeTextNotifier extends StateNotifier<TradeTextState> {
  TradeTextNotifier(this._webSocketService) : super(const TradeTextState()) {
    _messageSubscription = _webSocketService.messages.listen(_handleMessage);
  }

  final WebSocketService _webSocketService;
  late final StreamSubscription<BridgeInboundMessage> _messageSubscription;

  @override
  void dispose() {
    _messageSubscription.cancel();
    super.dispose();
  }

  /// Sends a PARSE_TRADE_TEXT for [text]. [context] is built by the caller
  /// from live DashboardState (balance/currency/availableSymbols) -- mirrors
  /// [DashboardNotifier.askAssistant]'s split between "build the context"
  /// (screen-visible state) and "send it" (this notifier).
  void parseText(String text, Map<String, dynamic> context, {String? accountId}) {
    state = const TradeTextState(parsing: true);
    final sent = _webSocketService.sendParseTradeText(text, context, accountId: accountId);
    if (!sent) {
      state = const TradeTextState(parseError: 'Not connected to the bridge');
    }
  }

  /// Clears the parsed intent and every confirm result -- "start a new
  /// sentence" or "close the card".
  void dismiss() => state = const TradeTextState();

  /// Sends one DEPLOY_STRATEGY_X per [readyPlans] leg via [dashboardNotifier],
  /// each with its own deployId. Defaults every leg to `gridCycles: 1` and
  /// `autoRecenter: true` -- the locked mitigation from
  /// docs/TEXT_TO_TRADES_PLAN.md's open risks: guards are evaluated once per
  /// deploy and never re-checked on recycle, so a text-deployed grid should
  /// not auto-recycle under a guard read for a sentence the trader may not
  /// remember composing, and `autoRecenter` removes any need for the price
  /// snapshot used at parse time to still be fresh at confirm time.
  void confirmBatch(List<TradeTextTradePlan> readyPlans, DashboardNotifier dashboardNotifier) {
    final results = <int, TradeTextConfirmResult>{...state.confirmResults};
    for (final plan in readyPlans) {
      final preset = plan.preset;
      final riskPercent = plan.totalRiskPercent;
      final resolvedSymbol = plan.resolvedSymbol;
      if (preset == null || riskPercent == null || resolvedSymbol == null) continue;

      final deployId = dashboardNotifier.deployStrategyXGrid(
        symbol: resolvedSymbol.broker,
        direction: plan.intent.side,
        rangeStart: preset.rangeStart,
        rangeEnd: preset.rangeEnd,
        gridLevels: preset.gridLevels,
        outerSL: preset.outerStopLoss,
        totalRiskPercent: riskPercent,
        autoRecenter: true,
        gridCycles: 1,
      );
      if (deployId != null) {
        results[plan.intentIndex] = TradeTextConfirmResult(deployId: deployId);
      }
    }
    state = state.copyWith(confirmResults: results);
  }

  void _handleMessage(BridgeInboundMessage message) {
    switch (message) {
      case BridgeBroadcastMessage(:final type, :final payload) when type == MessageType.tradeIntent:
        state = TradeTextState(intent: TradeIntentPayload.fromJson(payload));
      // Text-to-Trades failures (TRADE_TEXT_UNAVAILABLE/TRADE_TEXT_PROVIDER_ERROR)
      // resolve the pending parse inline on the card, same "catch before the
      // generic BridgeErrorMessage arm" stance dashboard_notifier.dart takes
      // for ASSISTANT_* -- see wsServer.ts's handleTradeTextQuery doc
      // comment for why this has its own codes rather than reusing those.
      case BridgeErrorMessage(:final code, :final detail) when code.startsWith('TRADE_TEXT_'):
        state = TradeTextState(parseError: humanGuardMessage(code, detail));
      // A rejection for one of THIS batch's deploys, matched by deployId
      // (BridgeErrorMessage.orderId) -- surfaced verbatim via the existing
      // humanGuardMessage/wire_labels.dart path, per the plan's "Surface
      // each rejection verbatim" requirement. Any other order's rejection
      // (a manual ticket, another form) simply finds no match and is a
      // silent no-op here -- it's handled by DashboardNotifier's own
      // generic order-feedback arm instead.
      case BridgeErrorMessage(:final code, :final detail, :final orderId) when orderId != null:
        _applyDeployOutcome(orderId!, rejected: true, message: humanGuardMessage(code, detail));
      default:
        break;
    }
  }

  void _applyDeployOutcome(String deployId, {required bool rejected, String? message}) {
    MapEntry<int, TradeTextConfirmResult>? match;
    for (final entry in state.confirmResults.entries) {
      if (entry.value.deployId == deployId) {
        match = entry;
        break;
      }
    }
    if (match == null) return;

    final results = {...state.confirmResults};
    results[match.key] = match.value.copyWith(rejected: rejected, rejectionMessage: message);
    state = state.copyWith(confirmResults: results);
  }
}
