import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/websocket_service.dart';
import '../state/dashboard_notifier.dart';
import '../state/dashboard_state.dart';

/// Single shared connection to vps_bridge for the app's lifetime.
final webSocketServiceProvider = Provider<WebSocketService>((ref) {
  final service = WebSocketService();
  service.connect();
  ref.onDispose(service.dispose);
  return service;
});

final dashboardProvider = StateNotifierProvider<DashboardNotifier, DashboardState>((ref) {
  final service = ref.watch(webSocketServiceProvider);
  return DashboardNotifier(service);
});
