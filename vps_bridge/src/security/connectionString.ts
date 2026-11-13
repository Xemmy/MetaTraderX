/**
 * One-paste pairing string for the phone app: `mtx1:` followed by the
 * base64url of a small JSON object {u: WSS url, k: HMAC secret, t: JWT}.
 * The app's Setup screen decodes it and fills its three fields. The format
 * is mirrored by android_app/lib/core/settings/connection_string.dart.
 */
export interface ConnectionParts {
  url: string;
  hmacSecret: string;
  token?: string;
}

export const CONNECTION_STRING_PREFIX = "mtx1:";

export function encodeConnectionString(parts: ConnectionParts): string {
  const body: Record<string, string> = { u: parts.url, k: parts.hmacSecret };
  if (parts.token) body.t = parts.token;
  return CONNECTION_STRING_PREFIX + Buffer.from(JSON.stringify(body), "utf8").toString("base64url");
}
