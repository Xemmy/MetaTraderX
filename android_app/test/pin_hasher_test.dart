import 'package:android_app/core/security/pin_hasher.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('hashPin', () {
    test('is deterministic for the same pin and salt', () {
      expect(hashPin('1234', 'salt-a'), hashPin('1234', 'salt-a'));
    });

    test('differs when the pin differs', () {
      expect(hashPin('1234', 'salt-a'), isNot(hashPin('4321', 'salt-a')));
    });

    test('differs when the salt differs', () {
      expect(hashPin('1234', 'salt-a'), isNot(hashPin('1234', 'salt-b')));
    });

    test('is a 64-character hex string (SHA-256)', () {
      final hash = hashPin('1234', 'salt');
      expect(hash.length, 64);
      expect(RegExp(r'^[0-9a-f]{64}$').hasMatch(hash), isTrue);
    });
  });

  group('generatePinSalt', () {
    test('generates a non-empty string', () {
      expect(generatePinSalt(), isNotEmpty);
    });

    test('generates a different value on every call', () {
      final salts = List.generate(20, (_) => generatePinSalt());
      expect(salts.toSet().length, salts.length);
    });
  });
}
