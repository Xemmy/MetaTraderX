import 'dart:convert';
import 'dart:typed_data';

import 'package:android_app/core/settings/bridge_settings.dart';
import 'package:android_app/core/settings/secure_key_value_store.dart';
import 'package:android_app/core/settings/settings_backup_service.dart';
import 'package:android_app/core/settings/settings_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MemoryStore implements SecureKeyValueStore {
  final Map<String, String> data = {};

  @override
  Future<String?> read(String key) async => data[key];

  @override
  Future<void> write(String key, String value) async => data[key] = value;

  @override
  Future<void> delete(String key) async => data.remove(key);
}

const _passphrase = 'correct horse';

// Low iteration count: the pure-Dart PBKDF2 would make the suite slow.
Future<SettingsBackupService> _service(_MemoryStore store, Map<String, Object> prefsInit) async {
  SharedPreferences.setMockInitialValues(prefsInit);
  return SettingsBackupService(
    settingsRepository: SettingsRepository(store: store),
    prefs: await SharedPreferences.getInstance(),
    kdfIterations: 10,
  );
}

void main() {
  test('round-trip restores connection and every pref type', () async {
    final source = _MemoryStore();
    await SettingsRepository(store: source).save(const BridgeSettings(
      wssUrl: 'wss://vps.example:8443',
      hmacSecret: 'hmac-secret',
      allowInsecureCertificates: true,
      authToken: 'jwt.token.value',
      backgroundKeepAliveMinutes: 30,
    ));
    final exporter = await _service(source, {
      'a_string': 'x',
      'a_bool': true,
      'an_int': 7,
      'a_double': 1.5,
      'a_list': ['p', 'q'],
      'app_lock_pin_hash': 'must-not-travel',
    });
    final bytes = await exporter.export(_passphrase);
    expect(utf8.decode(bytes), isNot(contains('jwt.token.value')));

    final target = _MemoryStore();
    final importer = await _service(target, {});
    final result = await importer.import(bytes, _passphrase);

    expect(result.connectionRestored, isTrue);
    expect(result.prefsRestored, 5);
    final restored = await SettingsRepository(store: target).load();
    expect(restored.wssUrl, 'wss://vps.example:8443');
    expect(restored.hmacSecret, 'hmac-secret');
    expect(restored.authToken, 'jwt.token.value');
    expect(restored.allowInsecureCertificates, isTrue);
    expect(restored.backgroundKeepAliveMinutes, 30);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('a_string'), 'x');
    expect(prefs.getBool('a_bool'), true);
    expect(prefs.getInt('an_int'), 7);
    expect(prefs.getDouble('a_double'), 1.5);
    expect(prefs.getStringList('a_list'), ['p', 'q']);
    expect(prefs.containsKey('app_lock_pin_hash'), isFalse);
  });

  test('wrong passphrase fails and writes nothing', () async {
    final source = _MemoryStore();
    final exporter = await _service(source, {'k': 'v'});
    final bytes = await exporter.export(_passphrase);

    final target = _MemoryStore();
    final importer = await _service(target, {});
    await expectLater(importer.import(bytes, 'wrong passphrase'), throwsA(isA<BackupException>()));
    expect(target.data, isEmpty);
    expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
  });

  test('tampered ciphertext is rejected', () async {
    final exporter = await _service(_MemoryStore(), {'k': 'v'});
    final bytes = await exporter.export(_passphrase);
    final envelope = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    final cipher = base64Decode(envelope['ciphertext'] as String);
    cipher[0] ^= 0xff;
    envelope['ciphertext'] = base64Encode(cipher);

    final importer = await _service(_MemoryStore(), {});
    await expectLater(
      importer.import(Uint8List.fromList(utf8.encode(jsonEncode(envelope))), _passphrase),
      throwsA(isA<BackupException>()),
    );
  });

  test('foreign file and unknown version are rejected', () async {
    final importer = await _service(_MemoryStore(), {});
    await expectLater(
      importer.import(Uint8List.fromList(utf8.encode('not json')), _passphrase),
      throwsA(isA<BackupException>()),
    );

    final exporter = await _service(_MemoryStore(), {});
    final envelope = jsonDecode(utf8.decode(await exporter.export(_passphrase))) as Map<String, dynamic>;
    envelope['version'] = 99;
    await expectLater(
      importer.import(Uint8List.fromList(utf8.encode(jsonEncode(envelope))), _passphrase),
      throwsA(isA<BackupException>()),
    );
  });

  test('short passphrase is rejected on export', () async {
    final exporter = await _service(_MemoryStore(), {});
    await expectLater(exporter.export('short'), throwsA(isA<BackupException>()));
  });

  test('export without a saved connection omits it and import leaves storage alone', () async {
    final exporter = await _service(_MemoryStore(), {'k': 'v'});
    final bytes = await exporter.export(_passphrase);

    final target = _MemoryStore();
    final importer = await _service(target, {});
    final result = await importer.import(bytes, _passphrase);
    expect(result.connectionRestored, isFalse);
    expect(target.data, isEmpty);
  });
}
