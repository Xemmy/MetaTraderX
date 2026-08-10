import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/network/connection_status.dart';
import '../../../core/theme/theme_context.dart';

class ConnectionStatusBadge extends StatelessWidget {
  const ConnectionStatusBadge({super.key, required this.status, this.lastError, this.onReconnect});

  final WebSocketConnectionStatus status;

  /// The most recent connection failure, if any. When present (and we're
  /// not currently connected), the badge becomes tappable to show it --
  /// otherwise there's no way to tell a TLS/cert problem apart from a
  /// wrong URL apart from a dropped connection.
  final String? lastError;

  /// Skips the reconnect backoff and retries right away
  /// ([WebSocketService.reconnectNow] via [DashboardNotifier.reconnectNow]).
  /// Null omits the affordance entirely (e.g. a caller with no notifier in
  /// scope) rather than showing a button that does nothing.
  final VoidCallback? onReconnect;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final (Color color, String label) = switch (status) {
      WebSocketConnectionStatus.connected => (tokens.positive, 'Connected'),
      WebSocketConnectionStatus.connecting => (tokens.brand, 'Connecting'),
      WebSocketConnectionStatus.reconnecting => (tokens.brand, 'Reconnecting'),
      WebSocketConnectionStatus.disconnected => (tokens.negative, 'Disconnected'),
    };

    final hasError = status != WebSocketConnectionStatus.connected && lastError != null;
    // Retrying mid-attempt is a no-op on the service side anyway (see
    // WebSocketService.reconnectNow), so the button is withheld rather than
    // shown disabled or silently doing nothing.
    final canRetry = onReconnect != null &&
        (status == WebSocketConnectionStatus.disconnected || status == WebSocketConnectionStatus.reconnecting);

    final badge = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 6),
          Text(label, style: Theme.of(context).textTheme.labelMedium),
          if (hasError) ...[
            const SizedBox(width: 4),
            Icon(Icons.info_outline, size: 16, color: Theme.of(context).colorScheme.outline),
          ],
        ],
      ),
    );

    final row = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (hasError)
          InkWell(borderRadius: BorderRadius.circular(20), onTap: () => _showErrorDialog(context, lastError!), child: badge)
        else
          badge,
        if (canRetry)
          IconButton(
            icon: const Icon(Icons.refresh, size: 18),
            tooltip: 'Retry now',
            visualDensity: VisualDensity.compact,
            onPressed: onReconnect,
          ),
      ],
    );

    return row;
  }

  void _showErrorDialog(BuildContext context, String error) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Connection error'),
        content: SingleChildScrollView(child: Text(error)),
        actions: [
          if (onReconnect != null && status != WebSocketConnectionStatus.connected)
            TextButton(
              onPressed: () {
                Navigator.of(dialogContext).pop();
                onReconnect!();
              },
              child: const Text('Retry now'),
            ),
          TextButton(
            onPressed: () => Clipboard.setData(ClipboardData(text: error)),
            child: const Text('Copy'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }
}
