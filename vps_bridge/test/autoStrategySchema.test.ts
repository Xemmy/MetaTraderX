import { describe, expect, it } from "vitest";
import { validatePayloadForType } from "../src/schemas/validator";

/**
 * Wire-level boundary checks for the Dashboard Auto-Strategy toggle
 * (ENABLE_AUTO_STRATEGY / DISABLE_AUTO_STRATEGY) -- both are no-field
 * commands, same shape as CANCEL_PENDINGS/CLOSE_ALL/NUKE_ALL.
 */
describe("ENABLE_AUTO_STRATEGY / DISABLE_AUTO_STRATEGY schema boundaries", () => {
  it("accepts an empty payload for ENABLE_AUTO_STRATEGY", () => {
    expect(validatePayloadForType("ENABLE_AUTO_STRATEGY", {}).valid).toBe(true);
  });

  it("accepts an empty payload for DISABLE_AUTO_STRATEGY", () => {
    expect(validatePayloadForType("DISABLE_AUTO_STRATEGY", {}).valid).toBe(true);
  });

  it("rejects unexpected fields on ENABLE_AUTO_STRATEGY", () => {
    expect(validatePayloadForType("ENABLE_AUTO_STRATEGY", { enabled: true }).valid).toBe(false);
  });

  it("rejects unexpected fields on DISABLE_AUTO_STRATEGY", () => {
    expect(validatePayloadForType("DISABLE_AUTO_STRATEGY", { reason: "manual" }).valid).toBe(false);
  });
});
