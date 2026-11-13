import 'dart:convert';

/// The three Setup fields carried by a one-paste pairing string
/// (`mtx1:` + base64url JSON {u, k, t}), printed by the bridge's
/// `npm run issue-token -- --url ...`. Mirrors
/// vps_bridge/src/security/connectionString.ts.
class ConnectionParts {
  const ConnectionParts({required this.url, required this.hmacSecret, this.token});

  final String url;
  final String hmacSecret;
  final String? token;
}

const String kConnectionStringPrefix = 'mtx1:';

/// Decodes a pairing string, or returns null when it is not one (wrong
/// prefix, bad encoding, missing url or secret, or a url that is not wss/ws).
ConnectionParts? parseConnectionString(String input) {
  final text = input.trim();
  if (!text.startsWith(kConnectionStringPrefix)) return null;
  try {
    var body = text.substring(kConnectionStringPrefix.length);
    body = base64Url.normalize(body);
    final decoded = jsonDecode(utf8.decode(base64Url.decode(body)));
    if (decoded is! Map<String, dynamic>) return null;
    final url = decoded['u'];
    final secret = decoded['k'];
    final token = decoded['t'];
    if (url is! String || secret is! String || url.isEmpty || secret.isEmpty) return null;
    final uri = Uri.tryParse(url);
    if (uri == null || (uri.scheme != 'wss' && uri.scheme != 'ws') || uri.host.isEmpty) return null;
    return ConnectionParts(url: url, hmacSecret: secret, token: token is String && token.isNotEmpty ? token : null);
  } catch (_) {
    return null;
  }
}

/// The first scanned code that is a valid pairing string, or null. Other QR
/// codes in view (or a damaged one) are ignored rather than reported.
String? pairingFromBarcodes(Iterable<String?> rawValues) {
  for (final raw in rawValues) {
    if (raw != null && parseConnectionString(raw) != null) return raw.trim();
  }
  return null;
}
