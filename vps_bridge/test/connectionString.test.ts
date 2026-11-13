import { describe, expect, it } from "vitest";
import { CONNECTION_STRING_PREFIX, encodeConnectionString, renderPairingQr } from "../src/security/connectionString";

describe("encodeConnectionString", () => {
  it("round-trips the three fields through base64url JSON", () => {
    const s = encodeConnectionString({ url: "wss://vps.example:8443", hmacSecret: "abc", token: "a.b.c" });
    expect(s.startsWith(CONNECTION_STRING_PREFIX)).toBe(true);
    const json = JSON.parse(Buffer.from(s.slice(CONNECTION_STRING_PREFIX.length), "base64url").toString("utf8"));
    expect(json).toEqual({ u: "wss://vps.example:8443", k: "abc", t: "a.b.c" });
  });

  it("omits the token key when there is none", () => {
    const s = encodeConnectionString({ url: "wss://x", hmacSecret: "k" });
    const json = JSON.parse(Buffer.from(s.slice(CONNECTION_STRING_PREFIX.length), "base64url").toString("utf8"));
    expect(json).toEqual({ u: "wss://x", k: "k" });
  });

  it("is URL and paste safe (no +, / or =)", () => {
    const s = encodeConnectionString({ url: "wss://x?a=b&c=d", hmacSecret: "???>>>", token: "t".repeat(200) });
    expect(s.slice(CONNECTION_STRING_PREFIX.length)).toMatch(/^[A-Za-z0-9_-]+$/);
  });
});

describe("renderPairingQr", () => {
  it("renders a scannable block-character QR for a connection string", () => {
    const qr = renderPairingQr(encodeConnectionString({ url: "wss://vps.example:8443", hmacSecret: "abc", token: "a.b.c" }));
    expect(qr.length).toBeGreaterThan(100);
    expect(qr).toMatch(/[█▀▄]/);
    expect(qr.split("\n").length).toBeGreaterThan(10);
  });
});
