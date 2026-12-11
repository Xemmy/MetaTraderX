import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { compareVersions, formatVersion, readFileVersion } from "../src/terminals/peVersion";
import { fakeExe } from "./helpers/fakePe";

describe("readFileVersion", () => {
  let dir: string;
  const write = (name: string, content: Buffer | string) => {
    const file = path.join(dir, name);
    fs.writeFileSync(file, content);
    return file;
  };

  beforeEach(() => {
    dir = fs.mkdtempSync(path.join(os.tmpdir(), "mtx-pe-"));
  });

  afterEach(() => {
    fs.rmSync(dir, { recursive: true, force: true });
  });

  it("reads the FileVersion of a 64-bit executable (MT5's build is the last part)", async () => {
    expect(await readFileVersion(write("terminal64.exe", fakeExe([5, 0, 0, 4755])))).toEqual([5, 0, 0, 4755]);
  });

  it("reads a 32-bit (PE32) executable too", async () => {
    expect(await readFileVersion(write("old.exe", fakeExe([5, 0, 0, 1234], { pe32: true })))).toEqual([5, 0, 0, 1234]);
  });

  it("keeps all four parts, including ones above 32767", async () => {
    expect(await readFileVersion(write("big.exe", fakeExe([65535, 40000, 3, 65535])))).toEqual([65535, 40000, 3, 65535]);
  });

  it("is undefined for a file that is not an executable", async () => {
    expect(await readFileVersion(write("text.exe", "exe"))).toBeUndefined();
    expect(await readFileVersion(write("empty.exe", ""))).toBeUndefined();
    expect(await readFileVersion(path.join(dir, "missing.exe"))).toBeUndefined();
  });

  it("is undefined when the headers are cut short or point outside the file", async () => {
    const whole = fakeExe([5, 0, 0, 4755]);
    expect(await readFileVersion(write("cut.exe", whole.subarray(0, 0x300)))).toBeUndefined();
    const wild = Buffer.from(whole);
    wild.writeUInt32LE(0x7fffff00, 0x3c);
    expect(await readFileVersion(write("wild.exe", wild))).toBeUndefined();
  });

  it("is undefined for an executable without a version resource", async () => {
    const bare = Buffer.from(fakeExe([5, 0, 0, 4755]));
    // Root directory entry id 16 (RT_VERSION) -> 3 (RT_ICON).
    bare.writeUInt32LE(3, 0x400 + 16);
    expect(await readFileVersion(write("bare.exe", bare))).toBeUndefined();
  });
});

describe("compareVersions / formatVersion", () => {
  it("orders by each part in turn", () => {
    expect(compareVersions([5, 0, 0, 4755], [5, 0, 0, 4620])).toBeGreaterThan(0);
    expect(compareVersions([5, 0, 0, 4620], [5, 0, 0, 4755])).toBeLessThan(0);
    expect(compareVersions([5, 0, 0, 4755], [5, 0, 0, 4755])).toBe(0);
    expect(compareVersions([6, 0, 0, 1], [5, 9, 9, 9999])).toBeGreaterThan(0);
  });

  it("prints the dotted form", () => {
    expect(formatVersion([5, 0, 0, 4755])).toBe("5.0.0.4755");
  });
});
