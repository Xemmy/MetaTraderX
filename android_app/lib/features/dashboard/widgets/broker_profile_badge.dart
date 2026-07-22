import 'package:flutter/material.dart';

import '../../../core/models/broker_profile.dart';

/// Display-only badge for the auto-detected broker -- there is no manual
/// selection, so this has no onSelected/onChanged callback.
class BrokerProfileBadge extends StatelessWidget {
  const BrokerProfileBadge({super.key, required this.detected, this.rawLabel});

  final BrokerProfile? detected;
  final String? rawLabel;

  @override
  Widget build(BuildContext context) {
    if (detected == null) {
      return const Text('Waiting for account...');
    }
    final label = detected == BrokerProfile.unknown ? (rawLabel ?? 'Unknown') : detected!.displayName;
    return Chip(label: Text(label));
  }
}
