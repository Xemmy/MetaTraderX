import qrcode from "qrcode-terminal";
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

/**
 * Renders [text] as a terminal QR code (half-block characters, so it fits an
 * ordinary window). Used by `issue-token --qr` so the app's Setup screen can
 * scan the pairing string instead of having it pasted.
 */
export function renderPairingQr(text: string): string {
  let out = "";
  qrcode.generate(text, { small: true }, (code: string) => {
    out = code;
  });
  return out;
}
