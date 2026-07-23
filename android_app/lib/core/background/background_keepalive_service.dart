import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import 'keepalive_task_handler.dart';

/// Thin wrapper around flutter_foreground_task, scoped to exactly one job:
/// keep the app process alive (so WebSocketService's own reconnect/heartbeat
/// logic keeps running) for a bounded grace period after the app is
/// backgrounded. Android requires a visible notification for the duration
/// the service is running -- there is no way around that, it's a platform
/// policy, not something this wrapper can hide.
class BackgroundKeepAliveService {
  static const _serviceId = 8420;

  bool _initialized = false;

  void _ensureInitialized() {
    if (_initialized) return;
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'metatraderx_keepalive',
        channelName: 'Connection keep-alive',
        channelDescription: 'Shown briefly after you leave the app, to keep the bridge connection alive.',
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(
        showNotification: false,
        playSound: false,
      ),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        allowWakeLock: true,
        allowWifiLock: true,
      ),
    );
    _initialized = true;
  }

  /// Checks (and if needed, requests) the notification permission the
  /// foreground service's notification requires on Android 13+. Returns
  /// false if the user declines -- callers should skip starting the
  /// service in that case rather than let it fail silently.
  Future<bool> ensureNotificationPermission() async {
    final current = await FlutterForegroundTask.checkNotificationPermission();
    if (current == NotificationPermission.granted) return true;
    final requested = await FlutterForegroundTask.requestNotificationPermission();
    return requested == NotificationPermission.granted;
  }

  Future<void> start({required String notificationText}) async {
    _ensureInitialized();
    if (await FlutterForegroundTask.isRunningService) return;
    await FlutterForegroundTask.startService(
      serviceId: _serviceId,
      serviceTypes: const [ForegroundServiceTypes.dataSync],
      notificationTitle: 'MetaTraderX',
      notificationText: notificationText,
      callback: keepAliveTaskStartCallback,
    );
  }

  Future<void> stop() async {
    if (!await FlutterForegroundTask.isRunningService) return;
    await FlutterForegroundTask.stopService();
  }
}
