import { afterEach, describe, expect, it } from "vitest";
import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import { rollLogFileIfLarge } from "../src/logger";

describe("rollLogFileIfLarge", () => {
  let dir: string | undefined;
  afterEach(() => {
    if (dir) fs.rmSync(dir, { recursive: true, force: true });
    dir = undefined;
  });

  const tmpFile = (bytes: number): string => {
    dir = fs.mkdtempSync(path.join(os.tmpdir(), "bridge-log-"));
    const file = path.join(dir, "bridge.log");
    fs.writeFileSync(file, "x".repeat(bytes));
    return file;
  };

  it("keeps a file under the cap where it is", () => {
    const file = tmpFile(10);
    expect(rollLogFileIfLarge(file, 100)).toBe(false);
    expect(fs.existsSync(file)).toBe(true);
  });

  it("rolls a file over the cap to .1, replacing the previous .1", () => {
    const file = tmpFile(200);
    fs.writeFileSync(`${file}.1`, "old");
    expect(rollLogFileIfLarge(file, 100)).toBe(true);
    expect(fs.existsSync(file)).toBe(false);
    expect(fs.readFileSync(`${file}.1`, "utf8")).toHaveLength(200);
  });

  it("is a no-op for a missing file or a disabled cap", () => {
    const file = tmpFile(200);
    expect(rollLogFileIfLarge(`${file}.missing`, 100)).toBe(false);
    expect(rollLogFileIfLarge(file, 0)).toBe(false);
  });
});
