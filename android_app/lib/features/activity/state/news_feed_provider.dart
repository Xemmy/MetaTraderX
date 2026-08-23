import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/bridge_inbound_message.dart';
import '../../../core/models/message_type.dart';
import '../../../core/models/news_feed.dart';
import '../../../core/network/websocket_service.dart';
import '../../dashboard/providers/dashboard_providers.dart';

/// News is identical for every account (docs/NEWS_FEED_PLAN.md), unlike
/// every other pull-reply feature (STRUCTURE_SNAPSHOT, REGIME_SNAPSHOT),
/// which stores into `AccountSnapshot` -> `copyWith` -> a `DashboardState`
/// getter. Storing it per-account would mean N copies of the same
/// headlines, and a bug the first time the trader switches accounts -- the
/// feed appearing to reset because the new account's snapshot has never
/// been populated. This is a deliberate divergence from that otherwise
/// uniform pattern, same shape as `watchlistProvider`/`alertRulesProvider`:
/// a standalone `StateNotifierProvider` outside `AccountSnapshot`.
final newsFeedProvider = StateNotifierProvider<NewsFeedNotifier, NewsFeed>((ref) {
  final service = ref.watch(webSocketServiceProvider);
  return NewsFeedNotifier(service);
});

class NewsFeedNotifier extends StateNotifier<NewsFeed> {
  NewsFeedNotifier(this._webSocketService) : super(NewsFeed.unconfigured) {
    _messageSubscription = _webSocketService.messages.listen((message) {
      try {
        _handleMessage(message);
      } catch (error, stackTrace) {
        // Same guard DashboardNotifier's own message subscription takes: one
        // malformed frame must not take the whole stream down with it.
        debugPrint('NewsFeedNotifier: dropped an unparseable bridge message: $error\n$stackTrace');
      }
    });
  }

  final WebSocketService _webSocketService;
  late final StreamSubscription<dynamic> _messageSubscription;

  /// Asks the bridge for the current news reading. Safe to call on every
  /// tab focus, first build, or refresh tap -- it is answered from the
  /// bridge's own cache, never relayed to MT5
  /// (websocket_service.dart's sendGetNews doc comment). Never on a
  /// widget-owned Timer -- periodic refresh is the bridge's job
  /// (news/newsPoller.ts), not the app's.
  void requestNews({String? accountId}) => _webSocketService.sendGetNews(accountId: accountId);

  void _handleMessage(BridgeInboundMessage message) {
    switch (message) {
      case BridgeBroadcastMessage(:final type, :final payload) when type == MessageType.newsFeed:
        state = NewsFeed.fromJson(payload);
      case BridgeErrorMessage(code: 'NEWS_UNAVAILABLE'):
        // A genuinely unconfigured bridge, not "configured but empty" --
        // see NewsFeed.unconfigured's doc comment for the distinction the
        // panel renders differently.
        state = NewsFeed.unconfigured;
      default:
        break;
    }
  }

  @override
  void dispose() {
    _messageSubscription.cancel();
    super.dispose();
  }
}
