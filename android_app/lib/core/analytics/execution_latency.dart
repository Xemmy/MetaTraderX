import '../models/trade_update.dart';

/// Formats the Phase 7 end-to-end execution trace on a [TradeUpdatePayload]
/// into the post-trade UI badge (e.g. "Executed in 42ms"). Null when the
/// update carries no trace (rejections, closes, broker/server-triggered
/// events, or a fill the EA couldn't correlate a trace for).
String? formatExecutionLatencyBadge(TradeUpdatePayload update) {
  final ms = update.executionLatencyMs;
  if (ms == null) return null;
  return 'Executed in ${ms}ms';
}
