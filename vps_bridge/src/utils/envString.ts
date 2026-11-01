/**
 * `process.env[name]`, with a blank value read as unset -- so
 * `envString("X") ?? fallback` falls back on both, the way config.ts's
 * envNumber already does for numbers.
 *
 * Plain `process.env.X ?? fallback` only catches unset, and .env.example
 * ships some keys blank on purpose, documented as "defaults when unset"
 * (`BRIDGE_CONTROL_FILE=`). A blank value then beat the default: the
 * supervisor polled a control file named "" (so the EA Control Panel's
 * Stop/Start/Restart never arrived), a blank path setting resolved to the
 * working directory itself, and a blank TCP_ALLOWED_IPS rejected every EA.
 *
 * Not for a key where blank means something (LOG_FILE= turns the log file
 * off), nor for the JWT issuer/audience, which existing tokens were minted
 * against.
 */
export function envString(name: string): string | undefined {
  const raw = process.env[name];
  return raw === undefined || raw.trim() === "" ? undefined : raw;
}
