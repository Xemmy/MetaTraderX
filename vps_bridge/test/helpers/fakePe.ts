/**
 * A minimal but well-formed PE image carrying a version resource, laid out
 * the way peVersion.ts reads one (Microsoft PE/COFF): DOS header with
 * e_lfanew, "PE\0\0" and the COFF header, an optional header (PE32+ by
 * default, PE32 on request) whose data directory 2 points at the resources,
 * one .rsrc section, the resource tree RT_VERSION (16) -> id 1 -> language
 * 0x409 -> data entry, and a VS_VERSIONINFO whose VS_FIXEDFILEINFO holds
 * `version` as the FileVersion. `padding` adds trailing bytes, so two builds
 * can differ in size as real ones do.
 */
export function fakeExe(
  version: readonly [number, number, number, number],
  options: { pe32?: boolean; padding?: number } = {}
): Buffer {
  const pe32 = options.pe32 === true;
  const optionalSize = pe32 ? 224 : 240;
  const peOffset = 0x80;
  const sectionTable = peOffset + 24 + optionalSize;
  const rawPointer = 0x400;
  const rva = 0x2000;
  const subdir = (offset: number) => (0x80000000 + offset) >>> 0;

  // .rsrc: three one-entry directories (24 bytes each), a data entry, then
  // VS_VERSIONINFO: 6-byte header, "VS_VERSION_INFO\0" in UTF-16 (32 bytes),
  // 2 bytes of padding, then the 52-byte VS_FIXEDFILEINFO.
  const rsrc = Buffer.alloc(88 + 92);
  const directory = (at: number, id: number, target: number) => {
    rsrc.writeUInt16LE(1, at + 14);
    rsrc.writeUInt32LE(id, at + 16);
    rsrc.writeUInt32LE(target, at + 20);
  };
  directory(0, 16, subdir(24));
  directory(24, 1, subdir(48));
  directory(48, 0x409, 72);
  rsrc.writeUInt32LE(rva + 88, 72);
  rsrc.writeUInt32LE(92, 76);
  rsrc.writeUInt16LE(92, 88);
  rsrc.writeUInt16LE(52, 90);
  rsrc.write("VS_VERSION_INFO\0", 94, "utf16le");
  const fixed = 88 + 40;
  const high = ((version[0] << 16) | version[1]) >>> 0;
  const low = ((version[2] << 16) | version[3]) >>> 0;
  rsrc.writeUInt32LE(0xfeef04bd, fixed);
  rsrc.writeUInt32LE(0x00010000, fixed + 4);
  rsrc.writeUInt32LE(high, fixed + 8);
  rsrc.writeUInt32LE(low, fixed + 12);
  rsrc.writeUInt32LE(high, fixed + 16);
  rsrc.writeUInt32LE(low, fixed + 20);

  const file = Buffer.alloc(rawPointer + rsrc.length + (options.padding ?? 0));
  file.write("MZ", 0, "latin1");
  file.writeUInt32LE(peOffset, 0x3c);
  file.write("PE\0\0", peOffset, "latin1");
  file.writeUInt16LE(pe32 ? 0x14c : 0x8664, peOffset + 4);
  file.writeUInt16LE(1, peOffset + 6);
  file.writeUInt16LE(optionalSize, peOffset + 20);
  const optional = peOffset + 24;
  const directories = pe32 ? 96 : 112;
  file.writeUInt16LE(pe32 ? 0x10b : 0x20b, optional);
  file.writeUInt32LE(16, optional + directories - 4);
  file.writeUInt32LE(rva, optional + directories + 16);
  file.writeUInt32LE(rsrc.length, optional + directories + 20);
  file.write(".rsrc", sectionTable, "latin1");
  file.writeUInt32LE(rsrc.length, sectionTable + 8);
  file.writeUInt32LE(rva, sectionTable + 12);
  file.writeUInt32LE(rsrc.length, sectionTable + 16);
  file.writeUInt32LE(rawPointer, sectionTable + 20);
  rsrc.copy(file, rawPointer);
  return file;
}
