import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../dashboard/providers/dashboard_providers.dart';
import '../state/trade_text_notifier.dart';

/// Text-to-Trades' own notifier, sharing the single [webSocketServiceProvider]
/// connection every other feature uses -- no second WSS connection, just
/// another independent listener on its broadcast `messages` stream (see
/// TradeTextNotifier's own doc comment).
final tradeTextProvider = StateNotifierProvider<TradeTextNotifier, TradeTextState>((ref) {
  final service = ref.watch(webSocketServiceProvider);
  return TradeTextNotifier(service);
});
