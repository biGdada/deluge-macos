#!/usr/bin/env python3
"""Lower the macOS deployment target encoded in bundled Mach-O files."""
import struct
import subprocess
import sys
from pathlib import Path

LC_BUILD_VERSION = 0x32
LC_VERSION_MIN_MACOSX = 0x24
MH_MAGIC = 0xFEEDFACE
MH_CIGAM = 0xCEFAEDFE
MH_MAGIC_64 = 0xFEEDFACF
MH_CIGAM_64 = 0xCFFAEDFE
FAT_MAGIC = 0xCAFEBABE
FAT_CIGAM = 0xBEBAFECA
FAT_MAGIC_64 = 0xCAFEBABF
FAT_CIGAM_64 = 0xBFBAFECA


def version_value(text: str) -> int:
    parts = [int(p) for p in text.split(".")]
    parts += [0] * (3 - len(parts))
    major, minor, patch = parts[:3]
    if not (0 <= major <= 255 and 0 <= minor <= 255 and 0 <= patch <= 255):
        raise ValueError(f"invalid macOS version: {text}")
    return (major << 16) | (minor << 8) | patch


def patch_slice(data: bytearray, start: int, size: int, target: int) -> int:
    if start + 4 > len(data):
        return 0
    magic = struct.unpack_from("<I", data, start)[0]
    count = 0

    if magic in (MH_MAGIC, MH_MAGIC_64):
        header_size = 28 if magic == MH_MAGIC else 32
        ncmds = struct.unpack_from("<I", data, start + 16)[0]
        sizeofcmds = struct.unpack_from("<I", data, start + 20)[0]
        off = start + header_size
        end = min(off + sizeofcmds, start + size, len(data))
        for _ in range(ncmds):
            if off + 8 > end:
                break
            cmd, cmdsize = struct.unpack_from("<II", data, off)
            if cmdsize < 8 or off + cmdsize > end:
                break
            if cmd == LC_BUILD_VERSION and cmdsize >= 24:
                platform, minos = struct.unpack_from("<II", data, off + 8)
                if platform == 1 and minos > target:
                    struct.pack_into("<I", data, off + 12, target)
                    count += 1
            elif cmd == LC_VERSION_MIN_MACOSX and cmdsize >= 16:
                minos = struct.unpack_from("<I", data, off + 8)[0]
                if minos > target:
                    struct.pack_into("<I", data, off + 8, target)
                    count += 1
            off += cmdsize
        return count

    if magic in (FAT_MAGIC, FAT_MAGIC_64):
        nfat = struct.unpack_from(">I", data, start + 4)[0]
        entry_size = 20 if magic == FAT_MAGIC else 32
        for i in range(nfat):
            off = start + 8 + i * entry_size
            if off + entry_size > len(data):
                break
            if magic == FAT_MAGIC:
                slice_off, slice_size = struct.unpack_from(">II", data, off + 8)
            else:
                slice_off, slice_size = struct.unpack_from(">QQ", data, off + 8)
            count += patch_slice(data, slice_off, slice_size, target)
        return count

    return 0


def patch_file(path: Path, target: int) -> int:
    data = bytearray(path.read_bytes())
    count = patch_slice(data, 0, len(data), target)
    if count:
        mode = path.stat().st_mode & 0o777
        path.chmod(mode | 0o200)
        try:
            path.write_bytes(data)
        finally:
            path.chmod(mode)
    return count


def main() -> int:
    if len(sys.argv) != 3:
        raise SystemExit("usage: patch-minos.py APP macOS_VERSION")
    app = Path(sys.argv[1])
    target = version_value(sys.argv[2])
    plist = app / "Contents/Info.plist"
    if not plist.exists():
        raise SystemExit(f"missing {plist}")

    subprocess.run(
        ["plutil", "-replace", "LSMinimumSystemVersion", "-string", sys.argv[2], "-o", plist, plist],
        check=True,
    )

    files = 0
    commands = 0
    for path in app.rglob("*"):
        if not path.is_file() or path.is_symlink():
            continue
        probe = subprocess.run(["file", "-b", str(path)], capture_output=True, text=True)
        if "Mach-O" not in probe.stdout:
            continue
        changed = patch_file(path, target)
        if changed:
            files += 1
            commands += changed
    print(f"deployment target: {sys.argv[2]}")
    print(f"Mach-O files patched: {files}")
    print(f"load commands patched: {commands}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
