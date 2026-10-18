import { describe, expect, it } from "vitest";
import { MESSAGE_TYPES } from "../src/schemas/types";
import { validateEnvelopeShape, validatePayloadForType } from "../src/schemas/validator";

const envelopeFor = (type: string) => ({
  type,
  timestamp: Date.now(),
  nonce: "nonce-1234",
  signature: "a".repeat(64),
  payload: {},
});

describe("MESSAGE_TYPES", () => {
  it("lists each wire type once", () => {
    expect(new Set(MESSAGE_TYPES).size).toBe(MESSAGE_TYPES.length);
  });

  it("is exactly what the envelope schema accepts", () => {
    for (const type of MESSAGE_TYPES) {
      expect(validateEnvelopeShape(envelopeFor(type)).valid, type).toBe(true);
    }
    expect(validateEnvelopeShape(envelopeFor("NOT_A_TYPE")).valid).toBe(false);
  });

  it("has a compiled payload validator for every type", () => {
    for (const type of MESSAGE_TYPES) {
      expect(() => validatePayloadForType(type, {}), type).not.toThrow();
    }
  });
});
