/**
 * Mints a JWT bearer token for one paired Android device, using this
 * bridge's own JWT_SECRET/JWT_ISSUER/JWT_AUDIENCE config -- the same
 * out-of-band provisioning flow already used for HMAC_SECRET: run this on
 * the VPS, copy the printed token into the app's setup screen once.
 *
 * Usage: npm run issue-token -- --sub <device-or-user-id> [--days 365]
 */
import "dotenv/config";
import { config } from "../src/config";
import { issueAccessToken } from "../src/security/jwt";

function parseArgs(argv: string[]): { sub?: string; days?: number } {
  const result: { sub?: string; days?: number } = {};
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === "--sub") result.sub = argv[++i];
    else if (argv[i] === "--days") result.days = Number(argv[++i]);
  }
  return result;
}

function main(): void {
  const { sub, days } = parseArgs(process.argv.slice(2));
  if (!sub) {
    // eslint-disable-next-line no-console
    console.error("Usage: npm run issue-token -- --sub <device-or-user-id> [--days 365]");
    process.exitCode = 1;
    return;
  }
  const expiresInDays = Number.isFinite(days) && days! > 0 ? days! : config.auth.defaultExpiresInDays;
  const token = issueAccessToken(sub, config.auth.jwtSecret, config.auth.issuer, config.auth.audience, expiresInDays);
  // eslint-disable-next-line no-console
  console.log(token);
}

main();
