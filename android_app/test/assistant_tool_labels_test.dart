import 'package:android_app/features/assistant/state/assistant_tool_labels.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('maps wire names to trader-readable labels', () {
    expect(assistantToolLabels(['get_positions', 'get_structure']), ['open positions', 'market structure']);
  });

  test('collapses lookups that share a label, keeping first-seen order', () {
    expect(
      assistantToolLabels(['get_trade_history_summary', 'get_news', 'get_trade_history']),
      ['trade history', 'news'],
    );
  });

  test('shows an unknown (newer-bridge) tool de-prefixed rather than dropping it', () {
    expect(assistantToolLabels(['get_swap_rates']), ['swap rates']);
  });

  test('is empty for no lookups', () {
    expect(assistantToolLabels(const []), isEmpty);
  });
});
