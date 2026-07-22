import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/network/connection_status.dart';

class ConnectionStatusBadge extends StatelessWidget {
  const ConnectionStatusBadge({super.key, required this.status, this.lastError});

  final WebSocketConnectionStatus status;

  /// The most recent connection failure, if any. When present (and we're
  /// not currently connected), the badge becomes tappable to show it --
  /// otherwise there's no way to tell a TLS/cert problem apart from a
  /// wrong URL apart from a dropped connection.
  final String? lastError;

  @override
  Widget build(BuildContext context) {
    final (Color color, String label) = switch (status) {
      WebSocketConnectionStatus.connected => (Colors.green, 'Connected'),
      WebSocketConnectionStatus.connecting => (Colors.amber, 'Connecting'),
      WebSocketConnectionStatus.reconnecting => (Colors.amber, 'Reconnecting'),
      WebSocketConnectionStatus.disconnected => (Colors.redAccent, 'Disconnected'),
    };

    final hasError = status != WebSocketConnectionStatus.connected && lastError != null;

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

    if (!hasError) return badge;

    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: () => _showErrorDialog(context, lastError!),
      child: badge,
    );
  }

  void _showErrorDialog(BuildContext context, String error) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Connection error'),
        content: SingleChildScrollView(child: Text(error)),
        actions: [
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
