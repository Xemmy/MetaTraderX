import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'bridge_settings.dart';
import 'settings_repository.dart';

/// Thrown for every user-facing backup failure (bad passphrase, corrupt or
/// foreign file, unsupported version). The message is safe to show as-is.
class BackupException implements Exception {
  const BackupException(this.message);

  final String message;

  @override
  String toString() => message;
}

class BackupImportResult {
  const BackupImportResult({required this.connectionRestored, required this.prefsRestored});

  final bool connectionRestored;
  final int prefsRestored;
}

/// Exports/imports the bridge connection (WSS URL, JWT, HMAC secret...) and
/// every SharedPreferences entry as one passphrase-encrypted file, so a new
/// phone or a reinstall does not mean re-entering everything.
///
/// File = JSON envelope `{format, version, kdf, nonce, ciphertext, mac}`;
/// the plaintext payload is AES-256-GCM encrypted with a key derived from the
/// passphrase via PBKDF2-HMAC-SHA256. Nothing is written until the file has
/// been decrypted and validated in full.
class SettingsBackupService {
  SettingsBackupService({
    required SettingsRepository settingsRepository,
    required SharedPreferences prefs,
    this.kdfIterations = defaultKdfIterations,
    DateTime Function()? now,
    String appVersion = '',
  })  : _settings = settingsRepository,
        _prefs = prefs,
        _now = now ?? DateTime.now,
        _appVersion = appVersion;

  static const String formatId = 'mtx-backup';
  static const int formatVersion = 1;
  static const int defaultKdfIterations = 200000;
  static const int minPassphraseLength = 8;

  /// Device-specific entries that must never travel: the App Lock PIN hash and
  /// salt are bound to this install, and restoring them would lock the user
  /// out with a PIN they cannot reproduce.
  static const List<String> excludedKeyPrefixes = ['app_lock_'];

  final SettingsRepository _settings;
  final SharedPreferences _prefs;
  final DateTime Function() _now;
  final String _appVersion;
  final int kdfIterations;

  static final _aes = AesGcm.with256bits();

  static String suggestedFileName(DateTime now) {
    String two(int v) => v.toString().padLeft(2, '0');
    return 'metatraderx-backup-${now.year}${two(now.month)}${two(now.day)}.mtxbak';
  }

  Future<Uint8List> export(String passphrase) async {
    _checkPassphrase(passphrase);

    Map<String, Object?>? connection;
    if (await _settings.hasPersistedConfig()) {
      final s = await _settings.load();
      connection = {
        'wssUrl': s.wssUrl,
        'hmacSecret': s.hmacSecret,
        'allowInsecureCertificates': s.allowInsecureCertificates,
        'authToken': s.authToken,
        'backgroundKeepAliveMinutes': s.backgroundKeepAliveMinutes,
      };
    }

    final prefs = <String, Object?>{};
    for (final key in _prefs.getKeys()) {
      if (_isExcluded(key)) continue;
      final value = _prefs.get(key);
      final encoded = _encodePref(value);
      if (encoded != null) prefs[key] = encoded;
    }

    final payload = utf8.encode(jsonEncode({
      'connection': connection,
      'prefs': prefs,
      'exportedAt': _now().toUtc().toIso8601String(),
      'appVersion': _appVersion,
    }));

    final salt = _randomBytes(16);
    final nonce = _randomBytes(12);
    final key = await _deriveKey(passphrase, salt, kdfIterations);
    final box = await _aes.encrypt(payload, secretKey: key, nonce: nonce);

    final envelope = {
      'format': formatId,
      'version': formatVersion,
      'kdf': {'alg': 'PBKDF2-HMAC-SHA256', 'iter': kdfIterations, 'salt': base64Encode(salt)},
      'nonce': base64Encode(nonce),
      'ciphertext': base64Encode(box.cipherText),
      'mac': base64Encode(box.mac.bytes),
    };
    return Uint8List.fromList(utf8.encode(jsonEncode(envelope)));
  }

  Future<BackupImportResult> import(Uint8List data, String passphrase) async {
    if (passphrase.isEmpty) throw const BackupException('Enter the backup passphrase.');

    final Map<String, dynamic> envelope;
    final List<int> salt;
    final List<int> nonce;
    final List<int> cipherText;
    final List<int> mac;
    final int iterations;
    try {
      final decoded = jsonDecode(utf8.decode(data));
      if (decoded is! Map<String, dynamic> || decoded['format'] != formatId) {
        throw const FormatException();
      }
      envelope = decoded;
      final kdf = envelope['kdf'] as Map<String, dynamic>;
      iterations = kdf['iter'] as int;
      salt = base64Decode(kdf['salt'] as String);
      nonce = base64Decode(envelope['nonce'] as String);
      cipherText = base64Decode(envelope['ciphertext'] as String);
      mac = base64Decode(envelope['mac'] as String);
    } catch (_) {
      throw const BackupException('This is not a MetaTraderX backup file.');
    }
    if (envelope['version'] != formatVersion) {
      throw const BackupException('This backup was made by a different app version and cannot be read.');
    }
    if (iterations < 1 || iterations > 5000000) {
      throw const BackupException('This is not a MetaTraderX backup file.');
    }

    final List<int> plain;
    try {
      final key = await _deriveKey(passphrase, salt, iterations);
      plain = await _aes.decrypt(SecretBox(cipherText, nonce: nonce, mac: Mac(mac)), secretKey: key);
    } on SecretBoxAuthenticationError {
      throw const BackupException('Wrong passphrase, or the file is damaged.');
    } catch (_) {
      throw const BackupException('Wrong passphrase, or the file is damaged.');
    }

    // Parse and validate everything before touching storage.
    BridgeSettings? connection;
    final prefsToWrite = <String, Object>{};
    try {
      final body = jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;
      final conn = body['connection'];
      if (conn is Map<String, dynamic>) {
        connection = BridgeSettings(
          wssUrl: conn['wssUrl'] as String,
          hmacSecret: conn['hmacSecret'] as String,
          allowInsecureCertificates: conn['allowInsecureCertificates'] as bool,
          authToken: (conn['authToken'] as String?) ?? '',
          backgroundKeepAliveMinutes:
              (conn['backgroundKeepAliveMinutes'] as int?) ?? BridgeSettings.defaultBackgroundKeepAliveMinutes,
        );
      }
      final prefs = body['prefs'];
      if (prefs is Map<String, dynamic>) {
        for (final entry in prefs.entries) {
          if (_isExcluded(entry.key)) continue;
          final decoded = _decodePref(entry.value);
          if (decoded != null) prefsToWrite[entry.key] = decoded;
        }
      }
    } catch (_) {
      throw const BackupException('The backup content is invalid.');
    }

    if (connection != null) await _settings.save(connection);
    for (final entry in prefsToWrite.entries) {
      final v = entry.value;
      if (v is String) {
        await _prefs.setString(entry.key, v);
      } else if (v is int) {
        await _prefs.setInt(entry.key, v);
      } else if (v is double) {
        await _prefs.setDouble(entry.key, v);
      } else if (v is bool) {
        await _prefs.setBool(entry.key, v);
      } else if (v is List<String>) {
        await _prefs.setStringList(entry.key, v);
      }
    }
    return BackupImportResult(connectionRestored: connection != null, prefsRestored: prefsToWrite.length);
  }

  static void _checkPassphrase(String passphrase) {
    if (passphrase.length < minPassphraseLength) {
      throw const BackupException('Use a passphrase of at least $minPassphraseLength characters.');
    }
  }

  static bool _isExcluded(String key) => excludedKeyPrefixes.any(key.startsWith);

  static Future<SecretKey> _deriveKey(String passphrase, List<int> salt, int iterations) {
    final pbkdf2 = Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: iterations, bits: 256);
    return pbkdf2.deriveKeyFromPassword(password: passphrase, nonce: salt);
  }

  static Uint8List _randomBytes(int length) {
    final random = Random.secure();
    return Uint8List.fromList(List<int>.generate(length, (_) => random.nextInt(256)));
  }

  static Map<String, Object?>? _encodePref(Object? value) {
    if (value is String) return {'t': 's', 'v': value};
    if (value is bool) return {'t': 'b', 'v': value};
    if (value is int) return {'t': 'i', 'v': value};
    if (value is double) return {'t': 'd', 'v': value};
    if (value is List) return {'t': 'l', 'v': value.map((e) => e.toString()).toList()};
    return null;
  }

  static Object? _decodePref(Object? raw) {
    if (raw is! Map) return null;
    final v = raw['v'];
    switch (raw['t']) {
      case 's':
        return v is String ? v : null;
      case 'b':
        return v is bool ? v : null;
      case 'i':
        return v is int ? v : null;
      case 'd':
        return v is num ? v.toDouble() : null;
      case 'l':
        return v is List ? v.map((e) => e.toString()).toList() : null;
    }
    return null;
  }
}
