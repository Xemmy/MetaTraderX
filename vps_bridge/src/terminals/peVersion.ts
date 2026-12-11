import * as fs from "node:fs";

/**
 * The FileVersion of a Windows executable -- what Explorer shows under
 * Properties > Details. For MT5's terminal64.exe the last part is the build
 * (5.0.0.3513 is build 3513, as reported in github.com/sandboxie-plus/
 * Sandboxie/issues/2492), which is how programFileSync.ts tells which
 * install is newer. All four parts are compared, so nothing here depends on
 * which part is the build -- only on newer builds having higher versions.
 *
 * Only the headers and the version resource are read, a few KB, never the
 * whole file. The layout is Microsoft's PE/COFF format: the DOS header points
 * (e_lfanew) at "PE\0\0" and the COFF header; the optional header (PE32 or
 * PE32+) lists the resource table as data directory 2; the section table
 * maps its RVA to a file offset; the resource tree goes type 16 (RT_VERSION)
 * -> name -> language -> data entry; and the data is a VS_VERSIONINFO whose
 * VS_FIXEDFILEINFO starts with the signature 0xFEEF04BD.
 *
 * Anything that is not a well-formed PE file with a version resource reads
 * as undefined, which callers treat as "unknown, change nothing".
 */

export type FileVersion = readonly [number, number, number, number];

const VS_FIXEDFILEINFO_SIGNATURE = 0xfeef04bd;
const RT_VERSION = 16;
const HIGH_BIT = 0x80000000;
/** Guards against a corrupt header sending the reader through huge tables. */
const MAX_SECTIONS = 96;
const MAX_DIRECTORY_ENTRIES = 1024;
const MAX_VERSION_RESOURCE_BYTES = 64 * 1024;

/** Negative, zero or positive as `a` is older than, the same as, or newer than `b`. */
export function compareVersions(a: FileVersion, b: FileVersion): number {
  for (let i = 0; i < 4; i++) {
    if (a[i] !== b[i]) return a[i] - b[i];
  }
  return 0;
}

export function formatVersion(version: FileVersion): string {
  return version.join(".");
}

export async function readFileVersion(file: string): Promise<FileVersion | undefined> {
  let handle: fs.promises.FileHandle | undefined;
  try {
    handle = await fs.promises.open(file, "r");
    const opened = handle;
    const size = (await opened.stat()).size;
    const read = async (offset: number, length: number): Promise<Buffer | undefined> => {
      if (!Number.isInteger(offset) || offset < 0 || length <= 0 || offset + length > size) return undefined;
      const buf = Buffer.alloc(length);
      const { bytesRead } = await opened.read(buf, 0, length, offset);
      return bytesRead === length ? buf : undefined;
    };

    const dos = await read(0, 64);
    if (!dos || dos.readUInt16LE(0) !== 0x5a4d) return undefined; // "MZ"
    const peOffset = dos.readUInt32LE(0x3c);
    const coff = await read(peOffset, 24);
    if (!coff || coff.readUInt32LE(0) !== 0x00004550) return undefined; // "PE\0\0"
    const sectionCount = coff.readUInt16LE(6);
    const optionalSize = coff.readUInt16LE(20);
    if (sectionCount === 0 || sectionCount > MAX_SECTIONS) return undefined;

    const optional = await read(peOffset + 24, optionalSize);
    if (!optional || optionalSize < 2) return undefined;
    const magic = optional.readUInt16LE(0);
    // Offset of the data directories: after NumberOfRvaAndSizes, which is 96
    // bytes into a PE32 optional header and 112 into a PE32+ one.
    const directories = magic === 0x20b ? 112 : magic === 0x10b ? 96 : -1;
    if (directories < 0 || optionalSize < directories + 3 * 8) return undefined;
    if (optional.readUInt32LE(directories - 4) < 3) return undefined;
    const resourceRva = optional.readUInt32LE(directories + 2 * 8);
    if (resourceRva === 0) return undefined;

    const sections = await read(peOffset + 24 + optionalSize, sectionCount * 40);
    if (!sections) return undefined;
    const fileOffsetOf = (rva: number): number | undefined => {
      for (let i = 0; i < sectionCount; i++) {
        const at = i * 40;
        const virtualSize = sections.readUInt32LE(at + 8);
        const virtualAddress = sections.readUInt32LE(at + 12);
        const rawSize = sections.readUInt32LE(at + 16);
        const rawPointer = sections.readUInt32LE(at + 20);
        if (rva >= virtualAddress && rva < virtualAddress + Math.max(virtualSize, rawSize)) {
          return rva - virtualAddress + rawPointer;
        }
      }
      return undefined;
    };
    const resourceBase = fileOffsetOf(resourceRva);
    if (resourceBase === undefined) return undefined;

    /**
     * OffsetToData of the entry with integer id `id` (any entry when undefined)
     * in the resource directory at `directory`, relative to the resource base.
     */
    const entryOf = async (directory: number, id?: number): Promise<number | undefined> => {
      const header = await read(resourceBase + directory, 16);
      if (!header) return undefined;
      const count = header.readUInt16LE(12) + header.readUInt16LE(14);
      if (count === 0 || count > MAX_DIRECTORY_ENTRIES) return undefined;
      const entries = await read(resourceBase + directory + 16, count * 8);
      if (!entries) return undefined;
      for (let i = 0; i < count; i++) {
        const name = entries.readUInt32LE(i * 8);
        // Named entries (high bit set) come first; RT_VERSION is an integer id.
        if (id === undefined || (name < HIGH_BIT && name === id)) return entries.readUInt32LE(i * 8 + 4);
      }
      return undefined;
    };
    const subdirectory = (offset: number | undefined): number | undefined =>
      offset !== undefined && offset >= HIGH_BIT ? offset - HIGH_BIT : undefined;

    const names = subdirectory(await entryOf(0, RT_VERSION));
    if (names === undefined) return undefined;
    const languages = subdirectory(await entryOf(names));
    if (languages === undefined) return undefined;
    const dataEntry = await entryOf(languages);
    if (dataEntry === undefined || dataEntry >= HIGH_BIT) return undefined;

    const data = await read(resourceBase + dataEntry, 8);
    if (!data) return undefined;
    const versionOffset = fileOffsetOf(data.readUInt32LE(0));
    const versionSize = Math.min(data.readUInt32LE(4), MAX_VERSION_RESOURCE_BYTES);
    if (versionOffset === undefined || versionSize < 52) return undefined;
    const version = await read(versionOffset, versionSize);
    if (!version) return undefined;

    // VS_FIXEDFILEINFO follows the "VS_VERSION_INFO" key and its padding.
    for (let at = 0; at + 16 <= version.length; at += 4) {
      if (version.readUInt32LE(at) !== VS_FIXEDFILEINFO_SIGNATURE) continue;
      const high = version.readUInt32LE(at + 8);
      const low = version.readUInt32LE(at + 12);
      return [high >>> 16, high & 0xffff, low >>> 16, low & 0xffff];
    }
    return undefined;
  } catch {
    return undefined;
  } finally {
    try {
      await handle?.close();
    } catch {
      // The version, if any, is already read.
    }
  }
}
