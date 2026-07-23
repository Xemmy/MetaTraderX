import 'package:flutter_foreground_task/flutter_foreground_task.dart';

/// Must be a top-level function per flutter_foreground_task's contract.
///
/// Deliberately a no-op handler: we don't need periodic background work.
/// Starting the foreground service is enough on its own to keep the whole
/// app process (including the main isolate, where WebSocketService's
/// reconnect loop actually lives) from being frozen by Android while
/// backgrounded. BackgroundKeepAliveService stops the service again after
/// the user's configured grace period.
@pragma('vm:entry-point')
void keepAliveTaskStartCallback() {
  FlutterForegroundTask.setTaskHandler(_KeepAliveTaskHandler());
}

class _KeepAliveTaskHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {}

  @override
  void onRepeatEvent(DateTime timestamp) {}

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {}
}
