import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/network/connection_status.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/theme_context.dart';
import '../../../core/utils/price_format.dart';
import '../../../core/utils/input_formatters.dart';

/// Shared pieces of the two standing-strategy deploy forms (Night Scalp and
/// Swing). Both arm a persisted rule on the EA rather than opening a trade,
/// so they share the explainer, numeric-field validation and deploy button.

/// Required positive number, optionally bounded by the schema's maximum.
String? validatePositiveNumber(String? value, String label, {double? max, bool integer = false}) {
  if (value == null || value.trim().isEmpty) return '$label is required';
  final parsed = integer ? int.tryParse(value.trim())?.toDouble() : double.tryParse(value.trim());
  if (parsed == null || parsed <= 0) {
    return integer ? '$label must be a positive whole number' : '$label must be a positive number';
  }
  if (max != null && parsed > max) return '$label must be at most ${_trim(max)}';
  return null;
}

/// Required whole GMT hour, 0-23.
String? validateHour(String? value, String label) {
  if (value == null || value.trim().isEmpty) return '$label is required';
  final parsed = int.tryParse(value.trim());
  if (parsed == null || parsed < 0 || parsed > 23) return '$label must be 0-23';
  return null;
}

String _trim(double v) => trimDecimals(v, 6);

/// Compact numeric field used by both forms.
class StandingNumberField extends StatelessWidget {
  const StandingNumberField({
    super.key,
    required this.controller,
    required this.label,
    required this.validator,
    this.integer = false,
  });

  final TextEditingController controller;
  final String label;
  final FormFieldValidator<String> validator;
  final bool integer;

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      controller: controller,
      keyboardType: integer ? TextInputType.number : const TextInputType.numberWithOptions(decimal: true),
      // A decimal comma ("0,5") is read as the point; without this the 11
      // Night Scalp / Swing fields failed or misread it.
      inputFormatters: integer ? [FilteringTextInputFormatter.digitsOnly] : decimalInputFormatters,
      decoration: InputDecoration(labelText: label),
      validator: validator,
    );
  }
}

/// "How this works" explainer at the top of each form -- it explains what
/// the trader is about to configure, so it arrives before the fields.
class StandingStrategyExplainer extends StatelessWidget {
  const StandingStrategyExplainer({super.key, required this.points});

  final List<({IconData icon, String text})> points;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.tokens;
    return Container(
      padding: AppSpacing.cardPadding,
      decoration: BoxDecoration(
        color: tokens.fillOf(tokens.brand),
        border: Border.all(color: tokens.strokeOf(tokens.brand)),
        borderRadius: context.shape.cardRadius,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.auto_graph, size: 18, color: tokens.brand),
              const SizedBox(width: AppSpacing.sm),
              Text('How this works', style: theme.textTheme.titleSmall),
            ],
          ),
          AppSpacing.gapMd,
          for (final point in points) ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(point.icon, size: 16, color: tokens.textSecondary),
                const SizedBox(width: AppSpacing.md),
                Expanded(child: Text(point.text, style: theme.textTheme.bodySmall)),
              ],
            ),
            if (point != points.last) AppSpacing.gapSm,
          ],
        ],
      ),
    );
  }
}

/// Deploy button that doubles as the reconnect affordance, same as the
/// VWAP Fade form's.
class StandingDeployButton extends StatelessWidget {
  const StandingDeployButton({
    super.key,
    required this.status,
    required this.submitting,
    required this.label,
    required this.onDeploy,
    required this.onReconnect,
  });

  final WebSocketConnectionStatus status;
  final bool submitting;
  final String label;
  final VoidCallback onDeploy;
  final VoidCallback onReconnect;

  @override
  Widget build(BuildContext context) {
    return FilledButton(
      onPressed: switch (status) {
        WebSocketConnectionStatus.connected => submitting ? null : onDeploy,
        WebSocketConnectionStatus.disconnected || WebSocketConnectionStatus.reconnecting => onReconnect,
        WebSocketConnectionStatus.connecting => null,
      },
      child: Text(switch (status) {
        WebSocketConnectionStatus.connected => label,
        WebSocketConnectionStatus.disconnected || WebSocketConnectionStatus.reconnecting => 'Not connected — tap to retry',
        WebSocketConnectionStatus.connecting => 'Connecting…',
      }),
    );
  }
}

/// Confirmation dialog listing every setting about to be deployed.
Future<bool?> confirmStandingDeploy(
  BuildContext context, {
  required String title,
  required String confirmLabel,
  required List<String> lines,
}) {
  return showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final line in lines) Text(line),
          const SizedBox(height: 12),
          Text(
            'The deploy is kept across EA restarts until you stop it from the Dashboard, but it only '
            'trades while Auto-Strategy is on -- and Auto-Strategy returns to its EA default after a restart.',
            style: Theme.of(dialogContext).textTheme.bodySmall,
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: Text(confirmLabel)),
      ],
    ),
  );
}
