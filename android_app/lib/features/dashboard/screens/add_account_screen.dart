import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/models/managed_terminal.dart';
import '../../../core/settings/archived_accounts_repository.dart';
import '../../../core/theme/app_experimental.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../widgets/exp/exp_widgets.dart';
import '../state/managed_terminals_provider.dart';

/// Add an MT5 account from the phone: the bridge starts a new MetaTrader 5
/// terminal on the VPS, logs it in and attaches BridgeEA (vps_bridge's
/// terminals/terminalProvisioner.ts). The account then appears in the
/// account list the usual way, once its EA connects.
///
/// The password lives only in this screen's text controller. It is sent
/// once, cleared from the field straight after, and never saved on the
/// phone; the bridge doesn't save it either.
class AddAccountScreen extends ConsumerStatefulWidget {
  const AddAccountScreen({super.key});

  @override
  ConsumerState<AddAccountScreen> createState() => _AddAccountScreenState();
}

class _AddAccountScreenState extends ConsumerState<AddAccountScreen> {
  final _formKey = GlobalKey<FormState>();
  final _loginController = TextEditingController();
  final _serverController = TextEditingController();
  final _passwordController = TextEditingController();
  final _symbolController = TextEditingController();
  AccountPreset _preset = AccountPreset.standardAccount;
  String _period = 'M15';
  bool _obscurePassword = true;

  @override
  void dispose() {
    _passwordController.clear();
    _loginController.dispose();
    _serverController.dispose();
    _passwordController.dispose();
    _symbolController.dispose();
    super.dispose();
  }

  void _submit() {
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
    final sent = ref.read(managedTerminalsProvider.notifier).addAccount(request);
    _passwordController.clear();
    final messenger = ScaffoldMessenger.of(context);
    if (!sent) {
      messenger.showSnackBar(const SnackBar(content: Text('Not connected to the bridge -- try again once connected.')));
      return;
    }
    // Re-adding an account that was archived (or deleted while archived) should show up again.
    ref.read(archivedAccountsProvider.notifier).unarchive(request.login);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          'Starting MetaTrader 5 for ${request.login}. It shows up in your accounts once it has logged in '
          '(usually under a minute).',
        ),
      ),
    );
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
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
                'the EA. The password goes to your bridge once over the encrypted connection and is not '
                'stored on this phone.',
                style: text.bodyMedium,
              ),
              AppSpacing.gapXl,
              TextFormField(
                key: const ValueKey('add-account-login'),
                controller: _loginController,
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
                decoration: const InputDecoration(
                  labelText: 'Server',
                  hintText: 'Exactly as in MT5, e.g. Exness-MT5Real8',
                ),
                keyboardType: TextInputType.text,
                validator: AddAccountRequest.validateServer,
              ),
              AppSpacing.gapLg,
              TextFormField(
                key: const ValueKey('add-account-password'),
                controller: _passwordController,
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
                onChanged: (value) {
                  if (value != null) setState(() => _preset = value);
                },
              ),
              AppSpacing.gapLg,
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    flex: 2,
                    child: TextFormField(
                      controller: _symbolController,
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
                      onChanged: (value) {
                        if (value != null) setState(() => _period = value);
                      },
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
              AppSpacing.gapXl,
              FilledButton(
                key: const ValueKey('add-account-submit'),
                onPressed: _submit,
                child: const Text('Add account'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
