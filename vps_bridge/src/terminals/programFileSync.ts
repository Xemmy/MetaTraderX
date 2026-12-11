import * as fs from "node:fs";
import * as path from "node:path";
import { compareVersions, formatVersion, readFileVersion, type FileVersion } from "./peVersion";

/**
 * Keeping the template and the accounts' terminals on one MetaTrader 5 build,
 * so an update has to be installed only once on the VPS.
 *
 * MT5's LiveUpdate cannot be switched off. It downloads a new build once for
 * every install on the machine and installs it into each terminal at its
 * next start, and where UAC is on that install asks for administrator
 * permission on the VPS desktop: one prompt per terminal, which an
 * unattended terminal waits on. A terminal that already has the newest
 * build has nothing to install. So before the bridge starts a terminal, it
 * copies the newest build it can find -- the template's, or one an account's
 * terminal installed itself -- into the template and into that terminal.
 *
 * Only the top-level programs move (terminal64.exe, metaeditor64.exe,
 * metatester64.exe and any DLLs there), never a folder: those hold the
 * account's settings, charts, history and logs. Builds are compared by
 * terminal64.exe's FileVersion (peVersion.ts); when either one can't be read,
 * nothing is copied, and a build is never replaced by an older one.
 */

export const TERMINAL_EXE = "terminal64.exe";
const PROGRAM_EXTENSIONS = new Set([".exe", ".dll"]);
const STAGED_SUFFIX = ".mtx-tmp";
const PREVIOUS_SUFFIX = ".mtx-prev";

/** True for the leftovers of an interrupted copy, which must never be cloned or copied on. */
export function isSyncLeftover(name: string): boolean {
  const lower = name.toLowerCase();
  return lower.endsWith(STAGED_SUFFIX) || lower.endsWith(PREVIOUS_SUFFIX);
}

/** The program files at the top of an MT5 folder, terminal64.exe last. */
export async function programFilesOf(dir: string): Promise<string[]> {
  const names = (await fs.promises.readdir(dir, { withFileTypes: true }))
    .filter((e) => e.isFile() && PROGRAM_EXTENSIONS.has(path.extname(e.name).toLowerCase()))
    .map((e) => e.name);
  // Last, so a copy that fails part-way can never leave a new terminal64.exe
  // next to old companions without being rolled back first.
  return [...names.filter((n) => n.toLowerCase() !== TERMINAL_EXE), ...names.filter((n) => n.toLowerCase() === TERMINAL_EXE)];
}

/** The build of the MT5 install in `dir`, or undefined when it can't be read. */
export function buildOf(dir: string): Promise<FileVersion | undefined> {
  return readFileVersion(path.join(dir, TERMINAL_EXE));
}

/** The install with the newest readable build among `dirs`, if any. */
export async function newestBuild(dirs: readonly string[]): Promise<{ dir: string; version: FileVersion } | undefined> {
  let best: { dir: string; version: FileVersion } | undefined;
  for (const dir of dirs) {
    const version = await buildOf(dir);
    if (version && (!best || compareVersions(version, best.version) > 0)) best = { dir, version };
  }
  return best;
}

/** Name, size and modification time of each of `names` in `dir`: unchanged means not rewritten meanwhile. */
async function stampOf(dir: string, names: readonly string[]): Promise<string> {
  const stats = await Promise.all(names.map((n) => fs.promises.stat(path.join(dir, n))));
  return stats.map((s, i) => `${names[i]}:${s.size}:${s.mtimeMs}`).join("|");
}

const sameNames = (a: readonly string[], b: readonly string[]) => [...a].sort().join("|") === [...b].sort().join("|");

async function exists(file: string): Promise<boolean> {
  try {
    await fs.promises.stat(file);
    return true;
  } catch {
    return false;
  }
}

/**
 * Copies the program files of the install in `from` over those in `to`, all
 * or nothing. Every file is first copied beside its target. The copied
 * terminal64.exe must read as `expected`, and the files in `from` must be
 * the same ones, with the same sizes and times, as before the copy: an
 * install that changed meanwhile (an update installing there) is not spread
 * further, since its files could be from two builds. Only then are the
 * targets swapped in, and a failed swap puts back the ones already swapped.
 * The terminal in `to` must not be running: the caller checks.
 *
 * Returns the names of the files replaced or added.
 */
export async function copyProgramFiles(from: string, to: string, expected: FileVersion): Promise<string[]> {
  const names = await programFilesOf(from);
  if (!names.some((n) => n.toLowerCase() === TERMINAL_EXE)) throw new Error(`${from} has no ${TERMINAL_EXE}`);
  const before = await stampOf(from, names);

  const staged: string[] = [];
  const unstage = () =>
    Promise.all(staged.map((n) => fs.promises.rm(path.join(to, n + STAGED_SUFFIX), { force: true }).catch(() => undefined)));
  try {
    for (const name of names) {
      const source = path.join(from, name);
      const copy = path.join(to, name + STAGED_SUFFIX);
      staged.push(name);
      await fs.promises.copyFile(source, copy);
      const { atime, mtime } = await fs.promises.stat(source);
      await fs.promises.utimes(copy, atime, mtime);
    }
    const terminal = names.find((n) => n.toLowerCase() === TERMINAL_EXE)!;
    const copied = await readFileVersion(path.join(to, terminal + STAGED_SUFFIX));
    if (!copied || compareVersions(copied, expected) !== 0) {
      throw new Error(
        `${from} changed during the copy (build ${copied ? formatVersion(copied) : "unreadable"}, expected ${formatVersion(expected)})`
      );
    }
    if (!sameNames(await programFilesOf(from), names) || (await stampOf(from, names)) !== before) {
      throw new Error(`${from} changed during the copy (program files replaced or added meanwhile; an update may be installing there)`);
    }
  } catch (err) {
    await unstage();
    throw err;
  }

  const swapped: { name: string; replaced: boolean }[] = [];
  try {
    for (const name of names) {
      const target = path.join(to, name);
      const previous = target + PREVIOUS_SUFFIX;
      const replaced = await exists(target);
      if (replaced) {
        await fs.promises.rm(previous, { force: true });
        await fs.promises.rename(target, previous);
      }
      try {
        await fs.promises.rename(target + STAGED_SUFFIX, target);
      } catch (err) {
        if (replaced) await fs.promises.rename(previous, target).catch(() => undefined);
        throw err;
      }
      swapped.push({ name, replaced });
    }
  } catch (err) {
    for (const { name, replaced } of swapped.reverse()) {
      const target = path.join(to, name);
      try {
        if (replaced) await fs.promises.rename(target + PREVIOUS_SUFFIX, target);
        else await fs.promises.rm(target, { force: true });
      } catch {
        // Best effort; the error below is what gets reported.
      }
    }
    await unstage();
    throw err;
  }

  // The swap is complete: the previous build's files are no longer needed
  // (one may still be held open by antivirus or a terminal; that's harmless).
  for (const { name, replaced } of swapped) {
    if (replaced) await fs.promises.rm(path.join(to, name + PREVIOUS_SUFFIX), { force: true }).catch(() => undefined);
  }
  return names;
}
