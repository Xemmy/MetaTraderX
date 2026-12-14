import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/settings/app_lock_providers.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_experimental.dart';
import '../../../core/theme/app_typography.dart';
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

  static const _maxPinLength = 8;

  void _addDigit(String digit) {
    if (_checking || _pinController.text.length >= _maxPinLength) return;
    setState(() {
      _error = null;
      _pinController.text += digit;
    });
  }

  void _backspace() {
    final text = _pinController.text;
    if (_checking || text.isEmpty) return;
    setState(() {
      _error = null;
      _pinController.text = text.substring(0, text.length - 1);
    });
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
                if (context.ornament.pinPad) ...[
                  _PinDots(length: _pinController.text.length, error: _error),
                  const SizedBox(height: 20),
                  _PinPad(
                    enabled: !_checking,
                    showBiometrics: state.useBiometrics,
                    onDigit: _addDigit,
                    onBackspace: _backspace,
                    onBiometrics: _tryBiometrics,
                  ),
                ] else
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
                if (state.useBiometrics && !context.ornament.pinPad) ...[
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

/// The PIN as dots: at least four slots, one more than typed up to eight,
/// filled in gilt as digits arrive. A wrong PIN shows its message under them.
class _PinDots extends StatelessWidget {
  const _PinDots({required this.length, required this.error});

  final int length;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final slots = (length + 1).clamp(4, 8);
    return Semantics(
      liveRegion: true,
      label: error ?? '$length digit${length == 1 ? '' : 's'} entered',
      child: ExcludeSemantics(
        child: Column(
          children: [
            SizedBox(
              height: 14,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < slots; i++)
                    Container(
                      width: 11,
                      height: 11,
                      margin: const EdgeInsets.symmetric(horizontal: 7),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: i < length ? (error == null ? tokens.brand : tokens.negative) : null,
                        border: Border.all(
                          color: i < length ? (error == null ? tokens.brand : tokens.negative) : tokens.border,
                          width: 1.5,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            SizedBox(
              height: 22,
              child: error == null
                  ? null
                  : Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(error!, style: context.text.labelMedium?.copyWith(color: tokens.negative)),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The app's own number pad: 1-9, a biometrics key (when enabled), 0 and
/// delete. Big round keys, no system keyboard, nothing animated beyond the
/// press feedback of the ink.
class _PinPad extends StatelessWidget {
  const _PinPad({
    required this.enabled,
    required this.showBiometrics,
    required this.onDigit,
    required this.onBackspace,
    required this.onBiometrics,
  });

  final bool enabled;
  final bool showBiometrics;
  final ValueChanged<String> onDigit;
  final VoidCallback onBackspace;
  final VoidCallback onBiometrics;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;

    Widget key({required Widget child, required String label, required VoidCallback? onTap, bool outlined = true}) {
      // ExcludeSemantics hides the InkWell's own tap action, so the outer
      // node must carry it -- otherwise a screen reader announces a button
      // it cannot activate.
      return Semantics(
        button: true,
        enabled: enabled && onTap != null,
        label: label,
        onTap: enabled ? onTap : null,
        child: ExcludeSemantics(
          child: SizedBox(
            width: 68,
            height: 68,
            child: Material(
              color: AppColors.transparent,
              shape: CircleBorder(side: BorderSide(color: outlined ? tokens.border : AppColors.transparent)),
              child: InkWell(customBorder: const CircleBorder(), onTap: enabled ? onTap : null, child: Center(child: child)),
            ),
          ),
        ),
      );
    }

    Widget digit(String d) => key(
          label: d,
          onTap: () => onDigit(d),
          child: Text(
            d,
            style: context.text.headlineSmall?.copyWith(fontWeight: FontWeight.w300, fontSize: 28, fontFeatures: AppTypography.numericFeatures),
          ),
        );

    Widget row(List<Widget> keys) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [for (var i = 0; i < keys.length; i++) ...[if (i > 0) const SizedBox(width: 26), keys[i]]],
          ),
        );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        row([digit('1'), digit('2'), digit('3')]),
        row([digit('4'), digit('5'), digit('6')]),
        row([digit('7'), digit('8'), digit('9')]),
        row([
          showBiometrics
              ? key(
                  label: 'Use biometrics',
                  outlined: false,
                  onTap: onBiometrics,
                  child: Icon(Icons.fingerprint, size: 30, color: tokens.brand),
                )
              : const SizedBox(width: 68, height: 68),
          digit('0'),
          key(
            label: 'Delete last digit',
            outlined: false,
            onTap: onBackspace,
            child: Icon(Icons.backspace_outlined, size: 24, color: tokens.textSecondary),
          ),
        ]),
      ],
    );
  }
}
