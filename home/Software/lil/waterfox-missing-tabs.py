#!/usr/bin/python3 -I
"""Print which of the given URLs are NOT already open in Waterfox (or about to be
restored by it), one per line, so comms.sh only opens the missing ones.

Usage: waterfox-missing-tabs.py URL...

A URL counts as open when some open tab's current page starts with it. The session
read is whichever is newest of:
  sessionstore-backups/recovery.jsonlz4  (live while Waterfox runs; restored after a crash)
  sessionstore.jsonlz4                   (written on a clean exit; restored on next start)
Closed tabs and closed windows are ignored. If no session file can be read, every URL
is printed (nothing to restore, so open them all).
"""
import configparser
import json
import os
import struct
import sys

WATERFOX = os.path.expanduser("~/.var/app/net.waterfox.waterfox/.waterfox")


def profile_dir():
    ini = configparser.ConfigParser()
    ini.read(os.path.join(WATERFOX, "profiles.ini"))
    for section in ini.sections():  # the [Install...] section names the profile in use
        if section.startswith("Install") and ini.has_option(section, "Default"):
            return os.path.join(WATERFOX, ini.get(section, "Default"))
    return None


def lz4_block_decompress(src, size):
    out = bytearray()
    i = 0
    while i < len(src):
        token = src[i]
        i += 1
        n = token >> 4  # literal length
        if n == 15:
            while True:
                b = src[i]
                i += 1
                n += b
                if b != 255:
                    break
        out += src[i:i + n]
        i += n
        if i >= len(src):  # the last sequence has literals only
            break
        offset = src[i] | (src[i + 1] << 8)
        i += 2
        m = token & 15  # match length - 4
        if m == 15:
            while True:
                b = src[i]
                i += 1
                m += b
                if b != 255:
                    break
        m += 4
        start = len(out) - offset
        for k in range(m):  # byte by byte: matches may overlap their own output
            out.append(out[start + k])
    if len(out) != size:
        raise ValueError("bad lz4 data")
    return bytes(out)


def read_mozlz4(path):
    with open(path, "rb") as f:
        data = f.read()
    if data[:8] != b"mozLz40\0":
        raise ValueError("not a mozlz4 file")
    (size,) = struct.unpack("<I", data[8:12])
    return json.loads(lz4_block_decompress(data[12:], size))


def open_urls(session):
    for window in session.get("windows", []):
        for tab in window.get("tabs", []):
            entries = tab.get("entries", [])
            index = tab.get("index", len(entries))  # 1-based current entry
            if entries and 1 <= index <= len(entries):
                yield entries[index - 1].get("url", "")


def main(wanted):
    session = None
    prof = profile_dir()
    if prof:
        candidates = [os.path.join(prof, "sessionstore-backups", "recovery.jsonlz4"),
                      os.path.join(prof, "sessionstore.jsonlz4")]
        candidates = [p for p in candidates if os.path.exists(p)]
        candidates.sort(key=os.path.getmtime, reverse=True)
        for path in candidates:
            try:
                session = read_mozlz4(path)
                break
            except (OSError, ValueError):
                continue
    have = list(open_urls(session)) if session else []
    for url in wanted:
        if not any(u.startswith(url) for u in have):
            print(url)


if __name__ == "__main__":
    main(sys.argv[1:])
