#!/usr/bin/env python3
"""waterfox-tabs.py: count the tabs open in Waterfox (Flatpak), per window.

Reads the live session file (sessionstore-backups/recovery.jsonlz4) of whichever profile saved one
most recently, i.e. the profile in use. Waterfox rewrites it every ~15 seconds while running.
The file is "mozLz4": the magic b"mozLz40\\0", a 4-byte little-endian decompressed size, then one
raw LZ4 block, decoded below so no lz4 module is needed.
"""
import glob
import json
import os
import struct
import sys

PROFILES = os.path.expanduser("~/.var/app/net.waterfox.waterfox/.waterfox")


def lz4_block_decompress(src, size):
    """Decode one raw LZ4 block (the format's spec, no frame header)."""
    dst = bytearray()
    i = 0
    while i < len(src):
        token = src[i]
        i += 1
        # literals: high nibble, 15 means more length bytes follow
        n = token >> 4
        if n == 15:
            while True:
                b = src[i]
                i += 1
                n += b
                if b != 255:
                    break
        dst += src[i:i + n]
        i += n
        if i >= len(src):  # the last sequence has literals only
            break
        # match: 2-byte offset back into the output, low nibble + 4 = length
        offset = src[i] | (src[i + 1] << 8)
        i += 2
        n = token & 15
        if n == 15:
            while True:
                b = src[i]
                i += 1
                n += b
                if b != 255:
                    break
        n += 4
        start = len(dst) - offset
        for k in range(n):  # byte by byte: a match may overlap what it copies
            dst.append(dst[start + k])
    if len(dst) != size:
        raise ValueError(f"decompressed {len(dst)} bytes, expected {size}")
    return bytes(dst)


def read_mozlz4(path):
    with open(path, "rb") as f:
        data = f.read()
    if data[:8] != b"mozLz40\0":
        raise ValueError(f"{path}: not a mozLz4 file")
    (size,) = struct.unpack("<I", data[8:12])
    return json.loads(lz4_block_decompress(data[12:], size))


def main():
    files = glob.glob(os.path.join(PROFILES, "*", "sessionstore-backups", "recovery.jsonlz4"))
    if not files:
        print("Waterfox: no session file found")
        return 1
    path = max(files, key=os.path.getmtime)
    session = read_mozlz4(path)
    windows = session.get("windows", [])
    counts = [len(w.get("tabs", [])) for w in windows]
    profile = os.path.basename(os.path.dirname(os.path.dirname(path)))
    per_window = " + ".join(str(c) for c in counts)
    print(f"Waterfox: {sum(counts)} tabs in {len(counts)} window{'s' if len(counts) != 1 else ''}"
          + (f" ({per_window})" if len(counts) > 1 else "")
          + f"  [profile {profile.split('.', 1)[-1]}]")
    return 0


if __name__ == "__main__":
    sys.exit(main())
