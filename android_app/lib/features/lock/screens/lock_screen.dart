import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/settings/app_lock_providers.dart';
import '../../../core/theme/app_experimental.dart';
import '../../../core/theme/theme_context.dart';
import '../../../widgets/exp/exp_widgets.dart';

/// Full-screen gate shown by `app.dart` whenever App Lock is enabled and the
/// session is locked (fresh launch, or resumed from background). Tries
/// biometrics automatically once per appearance when enabled, otherwise (or
/// on cancel/failure) falls back to the PIN field, which is always present
/// regardless -- biometrics is a shortcut, never the only way in.
class LockScreen extends ConsumerStatefulWidget {
  const LockScreen({super.key});

  @override
  ConsumerState<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends ConsumerState<LockScreen> {
  final _pinController = TextEditingController();
  String? _error;
  bool _checking = false;
  bool _triedBiometricsThisAppearance = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeTryBiometrics());
  }

  @override
  void dispose() {
    _pinController.dispose();
    super.dispose();
  }

  Future<void> _maybeTryBiometrics() async {
    if (_triedBiometricsThisAppearance) return;
    if (!ref.read(appLockProvider).useBiometrics) return;
    _triedBiometricsThisAppearance = true;
    await _tryBiometrics();
  }

  Future<void> _tryBiometrics() async {
    final service = ref.read(appLockServiceProvider);
    if (!await service.canUseBiometrics()) return;
    final ok = await service.authenticate();
    if (ok && mounted) ref.read(appLockProvider.notifier).unlock();
  }

  Future<void> _submitPin() async {
    if (_pinController.text.isEmpty) return;
    setState(() {
      _checking = true;
      _error = null;
    });
    final ok = await ref.read(appLockProvider.notifier).verifyPin(_pinController.text);
    if (!mounted) return;
    if (ok) {
      ref.read(appLockProvider.notifier).unlock();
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
    final state = ref.watch(appLockProvider);
    final theme = Theme.of(context);

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (context.isExperimental)
                  const ExpScreenHeader(
                    icon: Icons.lock_outline,
                    title: 'MetaTraderX is locked',
                    subtitle: 'Enter your PIN or use biometrics',
                  )
                else ...[
                  Icon(Icons.lock_outline, size: 48, color: context.tokens.brand),
                  const SizedBox(height: 16),
                  Text('MetaTraderX is locked', style: theme.textTheme.titleLarge),
                ],
                const SizedBox(height: 24),
                SizedBox(
                  width: 240,
                  child: TextField(
                    controller: _pinController,
                    autofocus: !state.useBiometrics,
                    obscureText: true,
                    keyboardType: TextInputType.number,
                    textAlign: TextAlign.center,
                    maxLength: 8,
                    decoration: InputDecoration(
                      labelText: 'PIN',
                      errorText: _error,
                      counterText: '',
                      border: const OutlineInputBorder(),
                    ),
                    onSubmitted: (_) => _submitPin(),
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: 240,
                  child: FilledButton(
                    onPressed: _checking ? null : _submitPin,
                    child: _checking
                        ? const SizedBox(
                            height: 18,
                            width: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('Unlock'),
                  ),
                ),
                if (state.useBiometrics) ...[
                  const SizedBox(height: 12),
                  TextButton.icon(
                    icon: const Icon(Icons.fingerprint),
                    label: const Text('Use biometrics'),
                    onPressed: _tryBiometrics,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
