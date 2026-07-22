import 'package:flutter/material.dart';

import '../../../core/network/connection_status.dart';

class ConnectionStatusBadge extends StatelessWidget {
  const ConnectionStatusBadge({super.key, required this.status});

  final WebSocketConnectionStatus status;

  @override
  Widget build(BuildContext context) {
    final (Color color, String label) = switch (status) {
      WebSocketConnectionStatus.connected => (Colors.green, 'Connected'),
      WebSocketConnectionStatus.connecting => (Colors.amber, 'Connecting'),
      WebSocketConnectionStatus.reconnecting => (Colors.amber, 'Reconnecting'),
      WebSocketConnectionStatus.disconnected => (Colors.redAccent, 'Disconnected'),
    };

    return Padding(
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
        ],
      ),
    );
  }
}
