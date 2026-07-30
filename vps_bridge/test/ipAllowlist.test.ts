import { describe, expect, it } from "vitest";
import { isIpAllowed, normalizeIp } from "../src/security/ipAllowlist";

describe("normalizeIp", () => {
  it("strips the IPv4-mapped IPv6 prefix", () => {
    expect(normalizeIp("::ffff:127.0.0.1")).toBe("127.0.0.1");
  });

  it("leaves a plain address untouched", () => {
    expect(normalizeIp("127.0.0.1")).toBe("127.0.0.1");
    expect(normalizeIp("::1")).toBe("::1");
  });
});

describe("isIpAllowed", () => {
  const allowlist = ["127.0.0.1", "::1", "10.0.0.5"];

  it("allows an exact match", () => {
    expect(isIpAllowed("10.0.0.5", allowlist)).toBe(true);
  });

  it("allows an IPv4-mapped form of an allowed plain IPv4 entry", () => {
    expect(isIpAllowed("::ffff:127.0.0.1", allowlist)).toBe(true);
  });

  it("rejects an address not on the list", () => {
    expect(isIpAllowed("203.0.113.9", allowlist)).toBe(false);
  });

  it("rejects an undefined remote address rather than throwing", () => {
    expect(isIpAllowed(undefined, allowlist)).toBe(false);
  });
});
