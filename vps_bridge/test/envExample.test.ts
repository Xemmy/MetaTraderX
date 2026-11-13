import { readFileSync } from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";

/** Every env var config.ts reads must be documented in .env.example. */
describe(".env.example", () => {
  const root = path.resolve(__dirname, "..");
  const config = readFileSync(path.join(root, "src/config.ts"), "utf8");
  const example = readFileSync(path.join(root, ".env.example"), "utf8");
  const keys = [...config.matchAll(/env[A-Za-z]*\(\s*"([A-Z][A-Z0-9_]*)"/g)].map((m) => m[1]);

  it("finds the config keys", () => {
    expect(keys.length).toBeGreaterThan(20);
  });

  it.each([...new Set(keys)])("documents %s", (key) => {
    expect(example).toMatch(new RegExp(`^#?\\s*${key}=`, "m"));
  });
});
