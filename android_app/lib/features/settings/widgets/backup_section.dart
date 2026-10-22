import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:share_plus/share_plus.dart';

import '../../../core/settings/settings_backup_service.dart';
import '../../../core/settings/settings_providers.dart';

/// Settings -> Backup: export the bridge connection (incl. JWT + HMAC secret)
/// and all app preferences to a passphrase-encrypted file, and restore it.
class BackupSection extends ConsumerWidget {
  const BackupSection({super.key});

  Future<SettingsBackupService> _service(WidgetRef ref) async => SettingsBackupService(
        settingsRepository: ref.read(settingsRepositoryProvider),
        prefs: await SharedPreferences.getInstance(),
      );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'The backup contains your bridge URL, access token (JWT) and HMAC secret. It is '
            'encrypted with the passphrase you choose -- keep both private. App Lock PINs are not included.',
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                key: const ValueKey('backup-export'),
                icon: const Icon(Icons.upload_file),
                label: const Text('Export settings'),
                onPressed: () => _export(context, ref),
              ),
              OutlinedButton.icon(
                key: const ValueKey('backup-import'),
                icon: const Icon(Icons.download),
                label: const Text('Import settings'),
                onPressed: () => _import(context, ref),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _export(BuildContext context, WidgetRef ref) async {
    final passphrase = await _askPassphrase(context, confirm: true, title: 'Encrypt backup');
    if (passphrase == null || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      final service = await _service(ref);
      final bytes = await service.export(passphrase);
      final name = SettingsBackupService.suggestedFileName(DateTime.now());
      await Share.shareXFiles(
        [XFile.fromData(bytes, name: name, mimeType: 'application/octet-stream')],
        fileNameOverrides: [name],
        subject: 'MetaTraderX settings backup',
      );
    } on BackupException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    } catch (e) {
      messenger.showSnackBar(const SnackBar(content: Text('Export failed.')));
    }
  }

  Future<void> _import(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    final picked = await FilePicker.platform.pickFiles(withData: true);
    final bytes = picked?.files.single.bytes;
    if (bytes == null || !context.mounted) return;

    final passphrase = await _askPassphrase(context, confirm: false, title: 'Backup passphrase');
    if (passphrase == null || !context.mounted) return;

    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Overwrite current settings?'),
        content: const Text(
          'Restoring replaces your bridge connection and the preferences stored in the backup.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const Text('Restore')),
        ],
      ),
    );
    if (ok != true) return;

    try {
      final service = await _service(ref);
      final result = await service.import(bytes, passphrase);
      ref.invalidate(settingsProvider);
      messenger.showSnackBar(SnackBar(
        content: Text(
          'Restored${result.connectionRestored ? ' connection and' : ''} ${result.prefsRestored} '
          'preferences. Restart the app to apply everything.',
        ),
      ));
    } on BackupException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    } catch (e) {
      messenger.showSnackBar(const SnackBar(content: Text('Import failed.')));
    }
  }

  Future<String?> _askPassphrase(BuildContext context, {required bool confirm, required String title}) {
    return showDialog<String>(
      context: context,
      builder: (_) => _PassphraseDialog(confirm: confirm, title: title),
    );
  }
}

class _PassphraseDialog extends StatefulWidget {
  const _PassphraseDialog({required this.confirm, required this.title});

  final bool confirm;
  final String title;

  @override
  State<_PassphraseDialog> createState() => _PassphraseDialogState();
}

class _PassphraseDialogState extends State<_PassphraseDialog> {
  final _first = TextEditingController();
  final _second = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _first.dispose();
    _second.dispose();
    super.dispose();
  }

  void _submit() {
    final value = _first.text;
    if (widget.confirm) {
      if (value.length < SettingsBackupService.minPassphraseLength) {
        setState(() => _error = 'At least ${SettingsBackupService.minPassphraseLength} characters.');
        return;
      }
      if (value != _second.text) {
        setState(() => _error = 'Passphrases do not match.');
        return;
      }
    } else if (value.isEmpty) {
      setState(() => _error = 'Enter the passphrase.');
      return;
    }
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            key: const ValueKey('backup-passphrase'),
            controller: _first,
            obscureText: true,
            autofocus: true,
            decoration: const InputDecoration(labelText: 'Passphrase'),
          ),
          if (widget.confirm)
            TextField(
              key: const ValueKey('backup-passphrase-confirm'),
              controller: _second,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'Repeat passphrase'),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(onPressed: _submit, child: const Text('OK')),
      ],
    );
  }
}
