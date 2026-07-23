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
  if (value is double && value.isFinite && value == value.truncateToDouble()) {
    // jsonEncode renders a whole-number double with a trailing ".0" (e.g.
    // "150.0"), but vps_bridge's canonicalize (JS has no int/double
    // distinction) renders the same value as "150" after a JSON.parse
    // round-trip. Left alone, that byte-level difference makes the two
    // sides' canonical forms diverge for any integral field value -- a
    // round stop-loss price, a whole risk percent -- and the bridge
    // rejects an otherwise-correct signature as SIGNATURE_INVALID.
    // Converting to int here matches JS's rendering exactly.
    return value.toInt();
  }
  return value;
}
