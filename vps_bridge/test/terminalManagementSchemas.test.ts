import { describe, expect, it } from "vitest";
import { validateEnvelopeShape, validatePayloadForType } from "../src/schemas/validator";
import { forwardedToEa } from "../src/relay";
import { mayManageTerminals } from "../src/ws/wsServer";

/**
 * ADD_ACCOUNT / RESTART_TERMINAL / LIST_MANAGED_TERMINALS are answered by the
 * bridge's terminal provisioner, never by an EA. The string patterns are the
 * part worth pinning hardest: every value lands on a line of the MT5 startup
 * ini, so a line break in any of them is an ini-injection, not a typo.
 */
const envelope = (type: string, payload: unknown) => ({
  type,
  timestamp: 1_700_000_000_000,
  nonce: "abcdefgh1234",
  signature: "a".repeat(64),
  payload,
});

const validAdd = { login: "25049779", server: "Exness-MT5Real8", password: "s3cret!Pass", preset: "Standard_Account" };

describe("terminal management envelope acceptance", () => {
  it.each(["ADD_ACCOUNT", "RESTART_TERMINAL", "STOP_TERMINAL", "START_TERMINAL", "DELETE_TERMINAL", "LIST_MANAGED_TERMINALS"])("accepts %s on the signed envelope", (type) => {
    expect(validateEnvelopeShape(envelope(type, {})).valid).toBe(true);
  });

  it.each(["ADD_ACCOUNT", "RESTART_TERMINAL", "STOP_TERMINAL", "START_TERMINAL", "DELETE_TERMINAL", "LIST_MANAGED_TERMINALS"])(
    "%s is not in relay.ts's forwardedToEa list",
    (type) => {
      expect(forwardedToEa).not.toContain(type);
    }
  );
});

describe("ADD_ACCOUNT payload schema", () => {
  it("accepts the required fields", () => {
    expect(validatePayloadForType("ADD_ACCOUNT", validAdd).valid).toBe(true);
  });

  it("accepts an explicit chart symbol and period", () => {
    const payload = { ...validAdd, chartSymbol: "XAUUSDm", chartPeriod: "H1" };
    expect(validatePayloadForType("ADD_ACCOUNT", payload).valid).toBe(true);
  });

  it.each(["login", "server", "password", "preset"])("requires %s", (field) => {
    const payload: Record<string, unknown> = { ...validAdd };
    delete payload[field];
    expect(validatePayloadForType("ADD_ACCOUNT", payload).valid).toBe(false);
  });

  it("rejects a non-numeric login (it is also a folder name: no path traversal)", () => {
    expect(validatePayloadForType("ADD_ACCOUNT", { ...validAdd, login: "../evil" }).valid).toBe(false);
  });

  it.each(["\n", "\r", "\u0000"])("rejects a password containing control character %j (ini injection)", (ch) => {
    const payload = { ...validAdd, password: `abc${ch}[StartUp]` };
    expect(validatePayloadForType("ADD_ACCOUNT", payload).valid).toBe(false);
  });

  it("rejects a server name containing a line break", () => {
    expect(validatePayloadForType("ADD_ACCOUNT", { ...validAdd, server: "Exness\nLogin=1" }).valid).toBe(false);
  });

  it("accepts a server name with spaces and parentheses", () => {
    expect(validatePayloadForType("ADD_ACCOUNT", { ...validAdd, server: "Broker Live (2)" }).valid).toBe(true);
  });

  it.each(["185.97.160.18:443", "access.broker.com:443", "mt5-eu.example.net:1950"])(
    "accepts the server as an address, %s (MT5's Server= takes host:port)",
    (server) => {
      expect(validatePayloadForType("ADD_ACCOUNT", { ...validAdd, server }).valid).toBe(true);
    }
  );

  it.each(["Broker Live:443", "host:port", "host:443\nLogin=1", "host:123456", ":443", "a:b:443", "[::1]:443"])(
    "rejects %j as a server (an address is host:port, nothing else)",
    (server) => {
      expect(validatePayloadForType("ADD_ACCOUNT", { ...validAdd, server }).valid).toBe(false);
    }
  );

  it("rejects an unknown preset", () => {
    expect(validatePayloadForType("ADD_ACCOUNT", { ...validAdd, preset: "Yolo" }).valid).toBe(false);
  });

  it("rejects an unknown period", () => {
    expect(validatePayloadForType("ADD_ACCOUNT", { ...validAdd, chartPeriod: "M7" }).valid).toBe(false);
  });

  it("rejects extra fields", () => {
    expect(validatePayloadForType("ADD_ACCOUNT", { ...validAdd, symbol: "EURUSD" }).valid).toBe(false);
  });

  it("never echoes the password in validation errors", () => {
    const result = validatePayloadForType("ADD_ACCOUNT", { ...validAdd, password: "hunter2\n" });
    expect(result.valid).toBe(false);
    expect(JSON.stringify(result.errors)).not.toContain("hunter2");
  });
});

describe("RESTART_TERMINAL payload schema", () => {
  it("accepts a login alone", () => {
    expect(validatePayloadForType("RESTART_TERMINAL", { login: "123" }).valid).toBe(true);
  });

  it("accepts a re-supplied password", () => {
    expect(validatePayloadForType("RESTART_TERMINAL", { login: "123", password: "new-pass" }).valid).toBe(true);
  });

  it("requires login", () => {
    expect(validatePayloadForType("RESTART_TERMINAL", {}).valid).toBe(false);
  });

  it("rejects a password containing a line break", () => {
    expect(validatePayloadForType("RESTART_TERMINAL", { login: "123", password: "a\nb" }).valid).toBe(false);
  });
});

describe("LIST_MANAGED_TERMINALS payload schema", () => {
  it("accepts an empty payload", () => {
    expect(validatePayloadForType("LIST_MANAGED_TERMINALS", {}).valid).toBe(true);
  });

  it("rejects any field", () => {
    expect(validatePayloadForType("LIST_MANAGED_TERMINALS", { login: "1" }).valid).toBe(false);
  });
});

describe("mayManageTerminals", () => {
  it("allows an unrestricted device (no accounts claim)", () => {
    expect(mayManageTerminals(undefined)).toBe(true);
  });

  it("refuses a device scoped to specific accounts, even ones it would add", () => {
    expect(mayManageTerminals(new Set(["25049779"]))).toBe(false);
  });

  it("refuses a device scoped to an empty set", () => {
    expect(mayManageTerminals(new Set())).toBe(false);
  });
});

describe.each(["STOP_TERMINAL", "START_TERMINAL", "DELETE_TERMINAL"])("%s payload schema", (type) => {
  it("accepts a numeric login", () => {
    expect(validatePayloadForType(type, { login: "25049779" }).valid).toBe(true);
  });
  it("rejects a missing, non-numeric or extra field", () => {
    expect(validatePayloadForType(type, {}).valid).toBe(false);
    expect(validatePayloadForType(type, { login: "12ab" }).valid).toBe(false);
    expect(validatePayloadForType(type, { login: "1", extra: 1 }).valid).toBe(false);
  });
});

describe("START_TERMINAL password", () => {
  it("is optional and bounded", () => {
    expect(validatePayloadForType("START_TERMINAL", { login: "1", password: "pw" }).valid).toBe(true);
    expect(validatePayloadForType("START_TERMINAL", { login: "1", password: "" }).valid).toBe(false);
  });
});
