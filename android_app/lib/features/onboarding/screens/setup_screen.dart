import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/app_config.dart';
import '../../../core/demo/demo_mode.dart';
import '../../../core/network/connection_check.dart';
import '../../../core/settings/bridge_settings.dart';
import '../../../core/settings/connection_string.dart';
import '../../../core/settings/settings_providers.dart';
import '../../../core/theme/app_experimental.dart';
import '../../../widgets/exp/exp_widgets.dart';
import 'qr_scan_screen.dart';

/// First-run onboarding (no persisted settings yet) and the "reconfigure"
/// screen reachable from the dashboard's settings icon. Either way, saving
/// invalidates [settingsProvider] so the rest of the app rebuilds against
/// the new connection details.
class SetupScreen extends ConsumerStatefulWidget {
  const SetupScreen({super.key, this.isReconfigure = false});

  final bool isReconfigure;

  @override
  ConsumerState<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends ConsumerState<SetupScreen> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _urlController;
  late final TextEditingController _secretController;
  late final TextEditingController _authTokenController;
  final TextEditingController _pairingController = TextEditingController();
  String? _pairingMessage;
  bool _allowInsecureCertificates = AppConfig.allowInsecureCertificates;
  int _backgroundKeepAliveMinutes = BridgeSettings.defaultBackgroundKeepAliveMinutes;
  bool _obscureSecret = true;
  bool _obscureAuthToken = true;
  bool _saving = false;
  bool _checking = false;
  List<ConnectionCheckStep>? _checkSteps;

  @override
  void initState() {
    super.initState();
    _urlController = TextEditingController(text: AppConfig.wssUrl);
    _secretController = TextEditingController(text: AppConfig.hmacSecret);
    _authTokenController = TextEditingController(text: AppConfig.authToken);
    if (widget.isReconfigure) {
      _loadCurrentSettings();
    }
  }

  Future<void> _loadCurrentSettings() async {
    final settings = await ref.read(settingsRepositoryProvider).load();
    if (!mounted) return;
    setState(() {
      _urlController.text = settings.wssUrl;
      _secretController.text = settings.hmacSecret;
      _authTokenController.text = settings.authToken;
      _allowInsecureCertificates = settings.allowInsecureCertificates;
      _backgroundKeepAliveMinutes = settings.backgroundKeepAliveMinutes;
    });
  }

  @override
  void dispose() {
    _urlController.dispose();
    _secretController.dispose();
    _authTokenController.dispose();
    _pairingController.dispose();
    super.dispose();
  }

  /// Fills the URL, shared-secret and token fields from a pasted pairing
  /// string (`npm run issue-token -- --sub <id> --url wss://host:8443`).
  void _applyPairingString(String value) {
    if (value.trim().isEmpty) {
      setState(() => _pairingMessage = null);
      return;
    }
    final parts = parseConnectionString(value);
    if (parts == null) {
      setState(() => _pairingMessage = 'Not a valid connection string yet.');
      return;
    }
    _urlController.text = parts.url;
    _secretController.text = parts.hmacSecret;
    _authTokenController.text = parts.token ?? '';
    _pairingController.clear();
    setState(() => _pairingMessage = 'Filled in the three fields below.');
  }

  Future<void> _scanQr() async {
    final scanned = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const QrScanScreen()),
    );
    if (scanned != null) _applyPairingString(scanned);
  }

  Future<void> _checkConnection() async {
    setState(() {
      _checking = true;
      _checkSteps = null;
    });
    final steps = await runConnectionCheck(
      url: _urlController.text,
      hmacSecret: _secretController.text,
      authToken: _authTokenController.text,
      allowInsecureCertificates: _allowInsecureCertificates,
    );
    if (!mounted) return;
    setState(() {
      _checking = false;
      _checkSteps = steps;
    });
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _saving = true);
    final settings = BridgeSettings(
      wssUrl: _urlController.text.trim(),
      hmacSecret: _secretController.text.trim(),
      allowInsecureCertificates: _allowInsecureCertificates,
      authToken: _authTokenController.text.trim(),
      backgroundKeepAliveMinutes: _backgroundKeepAliveMinutes,
    );
    await ref.read(settingsRepositoryProvider).save(settings);
    ref.invalidate(settingsProvider);
    if (!mounted) return;
    setState(() => _saving = false);
    if (widget.isReconfigure) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Connect to your bridge')),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Form(
            key: _formKey,
            child: ListView(
              children: [
                if (context.isExperimental) ...[
                  const ExpScreenHeader(
                    icon: Icons.link,
                    title: 'Bridge connection',
                    subtitle: 'Link the app to your VPS bridge',
                  ),
                  const SizedBox(height: 16),
                ],
                Text(
                  'Enter the WSS address and shared secret from your vps_bridge deployment.',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _pairingController,
                  decoration: InputDecoration(
                    labelText: 'Connection string (optional)',
                    hintText: 'Paste the mtx1:... line from the bridge',
                    helperText: _pairingMessage,
                  ),
                  onChanged: _applyPairingString,
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    key: const ValueKey('scan-qr'),
                    onPressed: _scanQr,
                    icon: const Icon(Icons.qr_code_scanner),
                    label: const Text('Scan QR code'),
                  ),
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: _urlController,
                  decoration: const InputDecoration(
                    labelText: 'Bridge WSS URL',
                    hintText: 'wss://your-vps:8443',
                  ),
                  keyboardType: TextInputType.url,
                  validator: _validateUrl,
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: _secretController,
                  decoration: InputDecoration(
                    labelText: 'HMAC shared secret',
                    suffixIcon: IconButton(
                      icon: Icon(_obscureSecret ? Icons.visibility : Icons.visibility_off),
                      onPressed: () => setState(() => _obscureSecret = !_obscureSecret),
                    ),
                  ),
                  obscureText: _obscureSecret,
                  validator: _validateSecret,
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: _authTokenController,
                  decoration: InputDecoration(
                    labelText: 'Access token (JWT, optional)',
                    hintText: 'From: npm run issue-token -- --sub <device-id>',
                    suffixIcon: IconButton(
                      icon: Icon(_obscureAuthToken ? Icons.visibility : Icons.visibility_off),
                      onPressed: () => setState(() => _obscureAuthToken = !_obscureAuthToken),
                    ),
                  ),
                  obscureText: _obscureAuthToken,
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    'Only required if your bridge has JWT_SECRET configured -- leave blank '
                    'otherwise. Separate from (and in addition to) the HMAC secret above.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Allow insecure certificates (dev only)'),
                  subtitle: const Text(
                    'Only for local development against a self-signed certificate -- '
                    'never enable this for a production bridge.',
                  ),
                  value: _allowInsecureCertificates,
                  onChanged: (value) => setState(() => _allowInsecureCertificates = value),
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<int>(
                  initialValue: _backgroundKeepAliveMinutes,
                  decoration: const InputDecoration(labelText: 'Keep connected in background for'),
                  items: [
                    for (final minutes in BridgeSettings.backgroundKeepAlivePresets)
                      DropdownMenuItem(
                        value: minutes,
                        child: Text(minutes == 0 ? 'Off' : '$minutes minutes'),
                      ),
                  ],
                  onChanged: (value) {
                    if (value != null) setState(() => _backgroundKeepAliveMinutes = value);
                  },
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    'Shows a notification while active (Android requires it). Then '
                    'disconnects to save battery until you reopen the app.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
                const SizedBox(height: 24),
                OutlinedButton.icon(
                  onPressed: _checking ? null : _checkConnection,
                  icon: _checking
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.network_check),
                  label: Text(_checking ? 'Checking…' : 'Check connection'),
                ),
                if (_checkSteps != null) ConnectionCheckResult(steps: _checkSteps!),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: _saving ? null : _save,
                  child: _saving
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Save & Connect'),
                ),
                if (!widget.isReconfigure)
                  TextButton(
                    key: const ValueKey('try-demo'),
                    onPressed: () => ref.read(demoModeProvider.notifier).state = true,
                    child: const Text('Just looking? Try the demo (sample data, nothing is sent)'),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String? _validateUrl(String? value) {
    final trimmed = value?.trim() ?? '';
    if (trimmed.isEmpty) return 'Required';
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.scheme != 'wss') return 'Must be a wss:// URL';
    return null;
  }

  String? _validateSecret(String? value) {
    if ((value?.trim() ?? '').isEmpty) return 'Required';
    return null;
  }
}

/// The step-by-step result list under the "Check connection" button.
class ConnectionCheckResult extends StatelessWidget {
  const ConnectionCheckResult({super.key, required this.steps});

  final List<ConnectionCheckStep> steps;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        children: [
          for (final step in steps)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                switch (step.status) {
                  ConnectionCheckStatus.ok => Icons.check_circle,
                  ConnectionCheckStatus.failed => Icons.error,
                  _ => Icons.remove_circle_outline,
                },
                color: switch (step.status) {
                  ConnectionCheckStatus.ok => scheme.primary,
                  ConnectionCheckStatus.failed => scheme.error,
                  _ => scheme.outline,
                },
              ),
              title: Text(step.title),
              subtitle: Text(step.detail),
            ),
        ],
      ),
    );
  }
}
