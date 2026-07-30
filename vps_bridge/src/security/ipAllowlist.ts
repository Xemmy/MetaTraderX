/**
 * Phase 8: "IP whitelisting between Node VPS and the MT5 terminal host."
 * Pure matching logic, kept separate from tcpBridge.ts's real sockets so it
 * can be unit tested without spinning up a TCP server.
 */

/**
 * `net.Socket.remoteAddress` reports IPv4 connections to a dual-stack
 * listener as IPv4-mapped IPv6 (`::ffff:127.0.0.1`) -- normalize that away
 * so an allowlist entry of plain `127.0.0.1` still matches.
 */
export function normalizeIp(address: string): string {
  const prefix = "::ffff:";
  return address.startsWith(prefix) ? address.slice(prefix.length) : address;
}

/** Exact-match allowlist check (no CIDR ranges -- the EA host set is small and static). */
export function isIpAllowed(remoteAddress: string | undefined, allowedIps: readonly string[]): boolean {
  if (!remoteAddress) return false;
  const normalized = normalizeIp(remoteAddress);
  return allowedIps.some((allowed) => normalizeIp(allowed) === normalized);
}
