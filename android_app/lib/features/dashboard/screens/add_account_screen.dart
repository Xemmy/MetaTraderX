import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/models/managed_terminal.dart';
import '../../../core/settings/archived_accounts_repository.dart';
import '../../../core/theme/app_experimental.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../widgets/exp/exp_widgets.dart';
import '../../../widgets/notice_banner.dart';
import '../state/managed_terminals_provider.dart';

/// Add an MT5 account from the phone: the bridge starts a new MetaTrader 5
/// terminal on the VPS, logs it in and attaches BridgeEA (vps_bridge's
/// terminals/terminalProvisioner.ts). The account then appears in the
/// account list the usual way, once its EA connects.
///
/// The screen stays open until the bridge has answered, so a refusal
/// (already set up on another server, the bridge's account limit, no
/// connection) shows up here, next to the details that caused it, instead of
/// as a toast after the form is gone. It closes once the bridge has taken
/// the account on; the rest of the progress shows on the account's row.
///
/// The password lives only in this screen's text controller: it goes to the
/// bridge once per Add, stays in the field only while this screen is open
/// (so a refused add can be corrected and sent again), and is never saved on
/// the phone. Whether the bridge keeps it is the VPS operator's setting
/// (TERMINAL_STORE_PASSWORDS_INSECURE, flagged in the bridge's log at
/// startup), so this screen deliberately says nothing about how passwords are
/// stored or secured.
class AddAccountScreen extends ConsumerStatefulWidget {
  const AddAccountScreen({super.key, this.initialLogin, this.initialServer, this.initialPreset});

  /// Pre-fill for "Try again" on a failed add. Never a password.
  final String? initialLogin;
  final String? initialServer;
  final AccountPreset? initialPreset;

  @override
  ConsumerState<AddAccountScreen> createState() => _AddAccountScreenState();
}

class _AddAccountScreenState extends ConsumerState<AddAccountScreen> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _loginController = TextEditingController(text: widget.initialLogin ?? '');
  late final TextEditingController _serverController = TextEditingController(text: widget.initialServer ?? '');
  final _passwordController = TextEditingController();
  final _symbolController = TextEditingController();
  late AccountPreset _preset = widget.initialPreset ?? AccountPreset.standardAccount;
  String _period = 'M15';
  bool _obscurePassword = true;

  /// Waiting for the bridge's answer: the form is locked so it cannot be
  /// sent twice.
  bool _submitting = false;

  /// Why the last attempt did not go through, shown above the button.
  String? _error;

  @override
  void dispose() {
    _passwordController.clear();
    _loginController.dispose();
    _serverController.dispose();
    _passwordController.dispose();
    _symbolController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting) return;
    if (!_formKey.currentState!.validate()) return;
    final symbol = _symbolController.text.trim();
    final request = AddAccountRequest(
      login: _loginController.text.trim(),
      server: _serverController.text.trim(),
      password: _passwordController.text,
      preset: _preset,
      chartSymbol: symbol.isEmpty ? null : symbol,
      chartPeriod: _period,
    );
    setState(() {
      _submitting = true;
      _error = null;
    });
    final outcome = await ref.read(managedTerminalsProvider.notifier).submitAddAccount(request);
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);

    final String? done = switch (outcome) {
      AddAccountStarted() => 'Adding ${request.login}: MetaTrader 5 is being set up on your VPS. It shows up in '
          'your accounts once it has logged in (usually under a minute).',
      AddAccountAlreadyThere(:final terminal) => _alreadyThereMessage(request.login, terminal),
      _ => null,
    };
    if (done != null) {
      _passwordController.clear();
      // Re-adding an account that was archived (or deleted while archived) should show up again.
      ref.read(archivedAccountsProvider.notifier).unarchive(request.login);
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(done)));
      Navigator.of(context).pop(true);
      return;
    }

    // A refusal also reaches the app-wide feedback toast; it is shown here,
    // beside the fields it is about, instead.
    if (outcome is AddAccountRefused) messenger.hideCurrentSnackBar();
    setState(() {
      _submitting = false;
      _error = switch (outcome) {
        AddAccountRefused(:final message) => message,
        AddAccountNotSent() => 'Not connected to the bridge -- try again once connected.',
        AddAccountNoAnswer(connectionLost: true) =>
          'The connection to the bridge dropped before it answered. Check your accounts before trying again: '
              'it may have started anyway.',
        _ => 'No answer from the bridge yet. It may still be setting the account up -- check your accounts '
            'before trying again.',
      };
    });
  }

  /// Nothing new was started because the bridge already has this login.
  static String _alreadyThereMessage(String login, ManagedTerminal? terminal) {
    if (terminal == null) return '$login is already connected to this bridge.';
    if (terminal.standby) return '$login is already on this bridge, powered off: use Power on on its row.';
    return switch (terminal.state) {
      ManagedTerminalState.running => '$login is already running on this bridge.',
      ManagedTerminalState.starting => '$login is already being set up on this bridge.',
      _ => '$login is already on this bridge but not connected: use Restart with password on its row.',
    };
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final editable = !_submitting;
    return Scaffold(
      appBar: AppBar(title: const Text('Add MT5 account')),
      body: SafeArea(
        child: Form(
          key: _formKey,
          child: ListView(
            padding: AppSpacing.pagePadding,
            children: [
              if (context.isExperimental) ...[
                const ExpScreenHeader(
                  icon: Icons.add_card_outlined,
                  title: 'Add MT5 account',
                  subtitle: 'A new terminal on your VPS, EA attached',
                ),
                AppSpacing.gapLg,
              ],
              Text(
                'Your bridge starts a new MetaTrader 5 terminal on the VPS for this account and attaches '
                'the EA.',
                style: text.bodyMedium,
              ),
              AppSpacing.gapXl,
              TextFormField(
                key: const ValueKey('add-account-login'),
                controller: _loginController,
                enabled: editable,
                decoration: const InputDecoration(labelText: 'Login', hintText: 'e.g. 25049779'),
                // Plain text keyboard (number row + suggestion strip) rather
                // than the bare numeric keypad; digits-only is enforced here.
                keyboardType: TextInputType.text,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                validator: AddAccountRequest.validateLogin,
              ),
              AppSpacing.gapLg,
              TextFormField(
                key: const ValueKey('add-account-server'),
                controller: _serverController,
                enabled: editable,
                decoration: const InputDecoration(
                  labelText: 'Server',
                  hintText:
                      'Exactly as in MT5, e.g. Exness-MT5Real8, or host:port',
                ),
                keyboardType: TextInputType.text,
                validator: AddAccountRequest.validateServer,
              ),
              AppSpacing.gapLg,
              TextFormField(
                key: const ValueKey('add-account-password'),
                controller: _passwordController,
                enabled: editable,
                decoration: InputDecoration(
                  labelText: 'Password',
                  suffixIcon: IconButton(
                    tooltip: _obscurePassword ? 'Show password' : 'Hide password',
                    icon: Icon(_obscurePassword ? Icons.visibility : Icons.visibility_off),
                    onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
                  ),
                ),
                obscureText: _obscurePassword,
                autocorrect: false,
                enableSuggestions: false,
                validator: AddAccountRequest.validatePassword,
              ),
              AppSpacing.gapLg,
              DropdownButtonFormField<AccountPreset>(
                initialValue: _preset,
                decoration: const InputDecoration(labelText: 'EA preset'),
                items: [
                  for (final preset in AccountPreset.values)
                    DropdownMenuItem(value: preset, child: Text(preset.label)),
                ],
                onChanged: editable
                    ? (value) {
                        if (value != null) setState(() => _preset = value);
                      }
                    : null,
              ),
              AppSpacing.gapLg,
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    flex: 2,
                    child: TextFormField(
                      controller: _symbolController,
                      enabled: editable,
                      decoration: const InputDecoration(labelText: 'Chart symbol (optional)', hintText: 'EURUSD'),
                      keyboardType: TextInputType.text,
                      validator: AddAccountRequest.validateChartSymbol,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: _period,
                      decoration: const InputDecoration(labelText: 'Timeframe'),
                      items: [
                        for (final period in AddAccountRequest.chartPeriods)
                          DropdownMenuItem(value: period, child: Text(period)),
                      ],
                      onChanged: editable
                          ? (value) {
                              if (value != null) setState(() => _period = value);
                            }
                          : null,
                    ),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.xs),
                child: Text(
                  'The chart the EA is attached to. Use your broker\'s own spelling (e.g. XAUUSDm).',
                  style: text.bodySmall,
                ),
              ),
              if (_error != null)
                NoticeBanner(
                  key: const ValueKey('add-account-error'),
                  headline: 'The account was not added',
                  detail: _error,
                  severity: NoticeSeverity.danger,
                  margin: const EdgeInsets.only(top: AppSpacing.lg),
                ),
              AppSpacing.gapXl,
              FilledButton(
                key: const ValueKey('add-account-submit'),
                onPressed: _submitting ? null : _submit,
                child: _submitting
                    ? const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                          SizedBox(width: AppSpacing.sm),
                          Text('Adding…'),
                        ],
                      )
                    : const Text('Add account'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
