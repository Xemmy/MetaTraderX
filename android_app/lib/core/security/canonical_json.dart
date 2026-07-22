import 'dart:convert';

/// Deterministic JSON serialization (object keys sorted recursively).
///
/// Must stay byte-for-byte identical to `vps_bridge/src/security/canonicalJson.ts`
/// so that a signature computed here verifies against the bridge's HMAC check.
String canonicalize(Object? value) {
  return jsonEncode(_sortValue(value));
}

Object? _sortValue(Object? value) {
  if (value is List) {
    return value.map(_sortValue).toList();
  }
  if (value is Map) {
    final sorted = <String, Object?>{};
    final keys = value.keys.map((k) => k.toString()).toList()..sort();
    for (final key in keys) {
      sorted[key] = _sortValue(value[key]);
    }
    return sorted;
  }
  return value;
}
