import 'package:flutter/material.dart';

import '../../../core/models/broker_profile.dart';

class AccountProfileSelector extends StatelessWidget {
  const AccountProfileSelector({super.key, required this.selected, required this.onChanged});

  final BrokerProfile selected;
  final ValueChanged<BrokerProfile> onChanged;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      children: [
        for (final profile in BrokerProfile.values)
          ChoiceChip(
            label: Text(profile.displayName),
            selected: selected == profile,
            onSelected: (_) => onChanged(profile),
          ),
      ],
    );
  }
}
