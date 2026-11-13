/**
 * Mints a JWT bearer token for one paired Android device, using this
 * bridge's own JWT_SECRET/JWT_ISSUER/JWT_AUDIENCE config -- the same
 * out-of-band provisioning flow already used for HMAC_SECRET: run this on
 * the VPS, copy the printed token into the app's setup screen once.
 *
 * Usage: npm run issue-token -- --sub <device-or-user-id> [--days 365]
 *                              [--accounts <id,id,...>] [--url wss://host:8443 [--qr]]
 *
 * `--qr` (with `--url`) also prints that string as a QR code the app can scan.
 * `--url` also prints a one-paste connection string (URL + HMAC secret +
 * token) that the app's Setup screen accepts in a single paste.
 *
 * `--accounts` scopes the token to specific MT5 account_ids: the bridge then
 * relays only those accounts' telemetry to this device and refuses commands
 * aimed anywhere else. Omit it for an unrestricted token, which is the right
 * choice for a single-trader bridge and what every token minted before this
 * option existed already is. Supply it when more than one person's device
 * connects to the same bridge -- without it they all see each other's
 * balances, positions and P&L.
 */
import "dotenv/config";
import { config } from "../src/config";
import { encodeConnectionString, renderPairingQr } from "../src/security/connectionString";
import { issueAccessToken } from "../src/security/jwt";

function parseArgs(argv: string[]): { sub?: string; days?: number; accounts?: string[]; url?: string; qr?: boolean } {
  const result: { sub?: string; days?: number; accounts?: string[]; url?: string; qr?: boolean } = {};
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === "--sub") result.sub = argv[++i];
    else if (argv[i] === "--days") result.days = Number(argv[++i]);
    else if (argv[i] === "--url") result.url = argv[++i];
    else if (argv[i] === "--qr") result.qr = true;
    else if (argv[i] === "--accounts") {
      result.accounts = (argv[++i] ?? "")
        .split(",")
        .map((a) => a.trim())
        .filter(Boolean);
    }
  }
  return result;
}

function main(): void {
  const { sub, days, accounts, url, qr } = parseArgs(process.argv.slice(2));
  if (!sub) {
    // eslint-disable-next-line no-console
    console.error(
      "Usage: npm run issue-token -- --sub <device-or-user-id> [--days 365] [--accounts <id,id,...>]"
    );
    process.exitCode = 1;
    return;
  }
  // An --accounts flag that parsed to nothing (e.g. `--accounts ""`) would
  // silently mint an UNRESTRICTED token, which is the opposite of what was
  // asked for. Refuse rather than quietly widening access.
  if (accounts !== undefined && accounts.length === 0) {
    // eslint-disable-next-line no-console
    console.error("--accounts was given but listed no account ids; omit the flag to mint an unrestricted token");
    process.exitCode = 1;
    return;
  }
  const expiresInDays = Number.isFinite(days) && days! > 0 ? days! : config.auth.defaultExpiresInDays;
  const token = issueAccessToken(
    sub,
    config.auth.jwtSecret,
    config.auth.issuer,
    config.auth.audience,
    expiresInDays,
    accounts
  );
  // eslint-disable-next-line no-console
  console.log(token);
  if (url) {
    // eslint-disable-next-line no-console
    console.log("\nConnection string (paste into the app's Setup screen):");
    const connection = encodeConnectionString({ url, hmacSecret: config.hmac.secret, token });
    // eslint-disable-next-line no-console
    console.log(connection);
    if (qr) {
      // eslint-disable-next-line no-console
      console.log("\nOr scan this with the app's Setup screen (Scan QR code):\n");
      // eslint-disable-next-line no-console
      console.log(renderPairingQr(connection));
    }
  } else if (qr) {
    // eslint-disable-next-line no-console
    console.error("--qr needs --url (the QR carries the connection string)");
    process.exitCode = 1;
  }
}

main();
