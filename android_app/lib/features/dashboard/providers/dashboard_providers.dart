import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/alert_rule.dart';
import '../../../core/models/queued_command.dart';
import '../../../core/network/command_queue_service.dart';
import '../../../core/network/websocket_service.dart';
import '../../../core/notifications/alert_notifier.dart';
import '../../../core/settings/alert_rules_repository.dart';
import '../../../core/settings/default_account_repository.dart';
import '../../../core/settings/feature_flags_providers.dart';
import '../../../core/settings/settings_providers.dart';
import '../state/dashboard_notifier.dart';
import '../../../core/demo/demo_mode.dart';
import '../state/dashboard_state.dart';

/// Single shared connection to vps_bridge for the app's lifetime, rebuilt
/// (old connection disposed, new one opened) whenever bridge settings
/// change. Only ever read once `settingsProvider` has resolved to a
/// non-null value -- the app router (see app.dart) doesn't build anything
/// that reads this provider until then, so `requireValue!` is safe here.
final webSocketServiceProvider = Provider<WebSocketService>((ref) {
  if (ref.watch(demoModeProvider)) {
    final demo = DemoWebSocketService()..connect();
    ref.onDispose(demo.dispose);
    return demo;
  }
  final settings = ref.watch(settingsProvider).requireValue!;
  final service = WebSocketService(
    url: settings.wssUrl,
    hmacSecret: settings.hmacSecret,
    allowInsecureCertificates: settings.allowInsecureCertificates,
    authToken: settings.authToken,
  );
  // Created alongside the connection rather than in its own lazily-read
  // provider, so queueable commands are protected from the very first send
  // whichever screen issues it. The queue reloads from disk, so rebuilding
  // the connection after a settings change keeps queued items.
  final queue = CommandQueueService(transport: service);
  service.attachCommandQueue(queue);
  unawaited(queue.start());
  service.connect();
  ref.onDispose(() {
    queue.dispose();
    service.dispose();
  });
  return service;
});

/// The offline command queue attached to [webSocketServiceProvider]. Null
/// for a service built without one (test overrides).
final commandQueueProvider = Provider<CommandQueueService?>((ref) {
  return ref.watch(webSocketServiceProvider).commandQueue;
});

/// Live list of queued commands (pending, in flight, expired, failed).
final commandQueueItemsProvider = StreamProvider<List<QueuedCommand>>((ref) async* {
  final queue = ref.watch(commandQueueProvider);
  if (queue == null) {
    yield const [];
    return;
  }
  yield queue.items;
  yield* queue.changes;
});

final dashboardProvider = StateNotifierProvider<DashboardNotifier, DashboardState>((ref) {
  final service = ref.watch(webSocketServiceProvider);
  final alertSync = AlertSyncController(
    rulesNotifier: ref.watch(alertRulesProvider.notifier),
    notificationService: ref.watch(alertNotificationServiceProvider),
    alertsEnabled: () => ref.read(featureFlagsProvider).showAlerts,
  );
  final notifier = DashboardNotifier(service, alertSync: alertSync);
  // The bridge evaluates alert rules, so every change goes straight to it --
  // including the async load from storage, and the Alerts feature switching
  // off (which clears the bridge's copy).
  ref.listen<List<AlertRule>>(alertRulesProvider, (_, __) => notifier.onAlertRulesChanged());
  ref.listen<bool>(featureFlagsProvider.select((f) => f.showAlerts), (_, __) => notifier.onAlertRulesChanged());
  // fireImmediately covers a default that loaded before this notifier existed;
  // later changes (the star in the account list, or the async load) re-apply.
  ref.listen<String?>(
    defaultAccountProvider,
    (_, next) => notifier.setDefaultAccount(next),
    fireImmediately: true,
  );
  return notifier;
});
