import { afterEach, describe, expect, it, vi } from "vitest";
import { envString } from "../src/utils/envString";

describe("envString", () => {
  afterEach(() => {
    vi.unstubAllEnvs();
  });

  it("reads a blank value as unset, so a ?? default applies (.env.example's BRIDGE_CONTROL_FILE=)", () => {
    vi.stubEnv("MTX_TEST_ENV_STRING", "");
    expect(envString("MTX_TEST_ENV_STRING") ?? "fallback").toBe("fallback");
    vi.stubEnv("MTX_TEST_ENV_STRING", "   ");
    expect(envString("MTX_TEST_ENV_STRING") ?? "fallback").toBe("fallback");
  });

  it("is undefined when unset, and the value itself when set", () => {
    expect(envString("MTX_TEST_ENV_STRING_NEVER_SET")).toBeUndefined();
    vi.stubEnv("MTX_TEST_ENV_STRING", "C:\\MT5\\control.json");
    expect(envString("MTX_TEST_ENV_STRING")).toBe("C:\\MT5\\control.json");
  });
});
