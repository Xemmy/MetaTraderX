import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/settings/app_lock_providers.dart';

const int _minPinLength = 4;
const int _maxPinLength = 8;

/// Prompts for a new PIN (entered twice) and saves it via
/// [AppLockNotifier.setPin]. Used both for the very first PIN (enabling the
/// lock) and for changing an existing one -- the caller is responsible for
/// verifying the old PIN first in the change case (see
/// [showVerifyPinDialog]), this dialog only ever writes a new one.
///
/// Returns true if a PIN was set, false if the dialog was cancelled.
Future<bool> showSetPinDialog(BuildContext context) async {
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => const _SetPinDialog(),
  );
  return result == true;
}

/// Prompts for the current PIN and checks it via
/// [AppLockNotifier.verifyPin]. Used to gate turning the lock off and to
/// gate changing the PIN -- both are meaningful enough to re-prove the PIN
/// for, the same "no destructive assumptions" stance CLAUDE.md states for
/// trading risk guards, applied here to a security setting instead.
///
/// Returns true once the PIN is confirmed correct, false if cancelled.
Future<bool> showVerifyPinDialog(BuildContext context, {required String title, required String body}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => _VerifyPinDialog(title: title, body: body),
  );
  return result == true;
}

class _SetPinDialog extends ConsumerStatefulWidget {
  const _SetPinDialog();

  @override
  ConsumerState<_SetPinDialog> createState() => _SetPinDialogState();
}

class _SetPinDialogState extends ConsumerState<_SetPinDialog> {
  final _pinController = TextEditingController();
  final _confirmController = TextEditingController();
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    _pinController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final pin = _pinController.text;
    final confirm = _confirmController.text;
    if (pin.length < _minPinLength) {
      setState(() => _error = 'PIN must be at least $_minPinLength digits');
      return;
    }
    if (pin != confirm) {
      setState(() => _error = 'PINs do not match');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    await ref.read(appLockProvider.notifier).setPin(pin);
    if (mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Set a PIN'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'This PIN unlocks MetaTraderX and is required to turn App Lock back off.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _pinController,
            obscureText: true,
            keyboardType: TextInputType.number,
            autofocus: true,
            maxLength: _maxPinLength,
            decoration: const InputDecoration(labelText: 'New PIN', counterText: ''),
            onSubmitted: (_) => _save(),
          ),
          TextField(
            controller: _confirmController,
            obscureText: true,
            keyboardType: TextInputType.number,
            maxLength: _maxPinLength,
            decoration: InputDecoration(labelText: 'Confirm PIN', counterText: '', errorText: _error),
            onSubmitted: (_) => _save(),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
        FilledButton(onPressed: _saving ? null : _save, child: const Text('Save')),
      ],
    );
  }
}

class _VerifyPinDialog extends ConsumerStatefulWidget {
  const _VerifyPinDialog({required this.title, required this.body});

  final String title;
  final String body;

  @override
  ConsumerState<_VerifyPinDialog> createState() => _VerifyPinDialogState();
}

class _VerifyPinDialogState extends ConsumerState<_VerifyPinDialog> {
  final _pinController = TextEditingController();
  String? _error;
  bool _checking = false;

  @override
  void dispose() {
    _pinController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _checking = true;
      _error = null;
    });
    final ok = await ref.read(appLockProvider.notifier).verifyPin(_pinController.text);
    if (!mounted) return;
    if (ok) {
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _checking = false;
      _error = 'Incorrect PIN';
    });
    _pinController.clear();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.body, style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 16),
          TextField(
            controller: _pinController,
            obscureText: true,
            keyboardType: TextInputType.number,
            autofocus: true,
            maxLength: _maxPinLength,
            decoration: InputDecoration(labelText: 'PIN', counterText: '', errorText: _error),
            onSubmitted: (_) => _submit(),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
        FilledButton(onPressed: _checking ? null : _submit, child: const Text('Confirm')),
      ],
    );
  }
}
