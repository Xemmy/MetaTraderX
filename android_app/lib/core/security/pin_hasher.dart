import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// Salted SHA-256 hashing for the App Lock PIN (see AppLockRepository).
///
/// The PIN itself is never persisted -- only a hash of it, alongside a
/// random per-install salt -- so a compromise of secure storage alone does
/// not hand over the PIN in plain text. Pure functions, deliberately
/// separate from AppLockRepository/AppLockNotifier, so the hashing itself
/// can be unit-tested without touching secure storage or Riverpod.

/// Generates a fresh random salt, base64url-encoded. Call once per PIN set
/// (including a PIN change) -- never reuse a salt across a new PIN.
String generatePinSalt({int bytes = 16}) {
  final random = Random.secure();
  final values = List<int>.generate(bytes, (_) => random.nextInt(256));
  return base64Url.encode(values);
}

/// SHA-256 of `salt:pin`, hex-encoded. Deterministic for a given
/// (pin, salt) pair -- this is what makes verification a plain string
/// comparison rather than needing the original PIN back.
String hashPin(String pin, String salt) {
  final digest = sha256.convert(utf8.encode('$salt:$pin'));
  return digest.toString();
}
