import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { readFileVersion } from "../src/terminals/peVersion";
import { copyProgramFiles, isSyncLeftover, newestBuild, programFilesOf } from "../src/terminals/programFileSync";
import { fakeExe } from "./helpers/fakePe";

describe("programFileSync", () => {
  let root: string;
  const dir = (name: string) => {
    const d = path.join(root, name);
    fs.mkdirSync(d, { recursive: true });
    return d;
  };
  const write = (d: string, name: string, content: Buffer | string) => fs.writeFileSync(path.join(d, name), content);
  const read = (d: string, name: string) => fs.readFileSync(path.join(d, name), "utf8");
  const leftovers = (d: string) => fs.readdirSync(d).filter(isSyncLeftover);

  beforeEach(() => {
    root = fs.mkdtempSync(path.join(os.tmpdir(), "mtx-sync-"));
  });

  afterEach(() => {
    vi.restoreAllMocks();
    fs.rmSync(root, { recursive: true, force: true });
  });

  /** Runs `change` once, right after the first file has been copied: an update landing mid-copy. */
  const changeAfterFirstCopy = (change: (copiedSource: string) => void) => {
    const copyFile = fs.promises.copyFile.bind(fs.promises);
    let done = false;
    vi.spyOn(fs.promises, "copyFile").mockImplementation(async (src, dest, mode) => {
      await copyFile(src, dest, mode);
      if (!done) {
        done = true;
        change(String(src));
      }
    });
  };

  /** An MT5 folder: terminal64.exe of `build`, an editor, a DLL, and data that must never move. */
  const install = (name: string, build: number, editor: string, extra: Record<string, string> = {}) => {
    const d = dir(name);
    write(d, "terminal64.exe", fakeExe([5, 0, 0, build], { padding: build }));
    write(d, "metaeditor64.exe", editor);
    for (const [file, content] of Object.entries(extra)) write(d, file, content);
    fs.mkdirSync(path.join(d, "config"), { recursive: true });
    write(path.join(d, "config"), "common.ini", `Login of ${name}`);
    write(d, "origin.txt", name);
    return d;
  };

  it("lists only the top-level programs, terminal64.exe last", async () => {
    const d = install("mt5", 4755, "editor", { "libz.DLL": "dll", "metatester64.exe": "tester", "terminal.ini": "ini" });
    fs.mkdirSync(path.join(d, "plugins.dll"));
    write(dir("mt5/MQL5"), "Inner.dll", "not top level");

    const names = await programFilesOf(d);
    expect(names.at(-1)).toBe("terminal64.exe");
    expect([...names].sort()).toEqual(["libz.DLL", "metaeditor64.exe", "metatester64.exe", "terminal64.exe"]);
  });

  it("recognises the leftovers of an interrupted copy", () => {
    expect(isSyncLeftover("terminal64.exe.mtx-tmp")).toBe(true);
    expect(isSyncLeftover("libz.dll.MTX-PREV")).toBe(true);
    expect(isSyncLeftover("terminal64.exe")).toBe(false);
    expect(isSyncLeftover("servers.dat.mtx-backup")).toBe(false);
  });

  it("finds the newest readable build and ignores folders it can't read", async () => {
    const older = install("older", 4620, "e");
    const newer = install("newer", 4755, "e");
    const broken = dir("broken");
    write(broken, "terminal64.exe", "not a PE file");
    const empty = dir("empty");

    expect(await newestBuild([older, broken, newer, empty])).toEqual({ dir: newer, version: [5, 0, 0, 4755] });
    expect(await newestBuild([broken, empty])).toBeUndefined();
  });

  it("swaps the newer programs in and leaves everything else as it was", async () => {
    const from = install("from", 4755, "new editor", { "new.dll": "new dll" });
    const to = install("to", 4620, "old editor", { "only-here.dll": "kept" });
    // A leftover of an earlier, interrupted copy is cleared on the way.
    write(to, "terminal64.exe.mtx-prev", "stale");
    const stamp = new Date("2026-01-02T03:04:05Z");
    fs.utimesSync(path.join(from, "terminal64.exe"), stamp, stamp);

    const copied = await copyProgramFiles(from, to, [5, 0, 0, 4755]);

    expect(copied.at(-1)).toBe("terminal64.exe");
    expect([...copied].sort()).toEqual(["metaeditor64.exe", "new.dll", "terminal64.exe"]);
    expect(await readFileVersion(path.join(to, "terminal64.exe"))).toEqual([5, 0, 0, 4755]);
    expect(read(to, "metaeditor64.exe")).toBe("new editor");
    expect(read(to, "new.dll")).toBe("new dll");
    expect(read(to, "only-here.dll")).toBe("kept");
    expect(read(path.join(to, "config"), "common.ini")).toBe("Login of to");
    expect(read(to, "origin.txt")).toBe("to");
    expect(fs.statSync(path.join(to, "terminal64.exe")).mtime.getTime()).toBe(stamp.getTime());
    expect(leftovers(to)).toEqual([]);
    expect(leftovers(from)).toEqual([]);
  });

  it("changes nothing when the source's build is not the one expected", async () => {
    const from = install("from", 4755, "new editor");
    const to = install("to", 4620, "old editor");

    await expect(copyProgramFiles(from, to, [5, 0, 0, 4800])).rejects.toThrow(/changed during the copy.*4755.*4800/);

    expect(await readFileVersion(path.join(to, "terminal64.exe"))).toEqual([5, 0, 0, 4620]);
    expect(read(to, "metaeditor64.exe")).toBe("old editor");
    expect(leftovers(to)).toEqual([]);
  });

  it("changes nothing when a source file is rewritten while it is being copied", async () => {
    const from = install("from", 4755, "new editor", { "new.dll": "new dll" });
    const to = install("to", 4620, "old editor");
    changeAfterFirstCopy((copied) => fs.writeFileSync(copied, "a newer build's file, longer than before"));

    await expect(copyProgramFiles(from, to, [5, 0, 0, 4755])).rejects.toThrow(/changed during the copy.*meanwhile/);

    expect(await readFileVersion(path.join(to, "terminal64.exe"))).toEqual([5, 0, 0, 4620]);
    expect(read(to, "metaeditor64.exe")).toBe("old editor");
    expect(fs.existsSync(path.join(to, "new.dll"))).toBe(false);
    expect(leftovers(to)).toEqual([]);
  });

  it("changes nothing when a program file appears in the source during the copy", async () => {
    const from = install("from", 4755, "new editor");
    const to = install("to", 4620, "old editor");
    changeAfterFirstCopy(() => write(from, "added.dll", "new"));

    await expect(copyProgramFiles(from, to, [5, 0, 0, 4755])).rejects.toThrow(/changed during the copy.*meanwhile/);

    expect(read(to, "metaeditor64.exe")).toBe("old editor");
    expect(fs.existsSync(path.join(to, "added.dll"))).toBe(false);
    expect(leftovers(to)).toEqual([]);
  });

  it("refuses a source without terminal64.exe", async () => {
    const from = dir("from");
    write(from, "metaeditor64.exe", "new editor");
    const to = install("to", 4620, "old editor");

    await expect(copyProgramFiles(from, to, [5, 0, 0, 4755])).rejects.toThrow(/no terminal64\.exe/);
    expect(read(to, "metaeditor64.exe")).toBe("old editor");
    expect(leftovers(to)).toEqual([]);
  });

  it("puts back the files already swapped when a later swap fails", async () => {
    const from = install("from", 4755, "new editor", { "new.dll": "new dll" });
    const to = install("to", 4620, "old editor");
    // terminal64.exe is swapped last; a folder where its backup goes makes that swap fail.
    const blocker = path.join(to, "terminal64.exe.mtx-prev");
    fs.mkdirSync(blocker);
    write(blocker, "inside", "x");

    // The failure is the backup of terminal64.exe, so the other files were already swapped.
    await expect(copyProgramFiles(from, to, [5, 0, 0, 4755])).rejects.toMatchObject({ code: "ERR_FS_EISDIR" });

    expect(await readFileVersion(path.join(to, "terminal64.exe"))).toEqual([5, 0, 0, 4620]);
    expect(read(to, "metaeditor64.exe")).toBe("old editor");
    expect(fs.existsSync(path.join(to, "new.dll"))).toBe(false);
    expect(fs.readdirSync(to).filter((n) => n.endsWith(".mtx-tmp"))).toEqual([]);
    expect(fs.readdirSync(to).filter((n) => n.endsWith(".mtx-prev"))).toEqual(["terminal64.exe.mtx-prev"]);
  });
});
