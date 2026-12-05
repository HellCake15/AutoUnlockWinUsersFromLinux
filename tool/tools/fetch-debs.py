#!/usr/bin/env python3
"""Download a fixed set of Debian packages plus a local Packages index.

Usage: fetch-debs.py <suite> <dest-dir> <package> [package ...]

The packages are fetched from deb.debian.org (main, amd64). Every .deb is
verified against the SHA256 field of the Packages index before it is kept,
so a corrupted or truncated download can never end up in the live image.
"""

import hashlib
import lzma
import os
import sys
import urllib.request

BASE = "https://deb.debian.org/debian"
INDEX_URL = BASE + "/dists/{suite}/main/binary-amd64/Packages.xz"


def parse_index(path):
    packages = {}
    stanza = {}
    key = None
    with open(path, encoding="utf-8", errors="replace") as handle:
        for line in handle:
            line = line.rstrip("\n")
            if not line:
                if "Package" in stanza:
                    packages[stanza["Package"]] = stanza
                stanza = {}
                key = None
                continue
            if line[0] in " \t" and key:
                stanza[key] += "\n" + line
                continue
            field, _, value = line.partition(": ")
            stanza[field] = value
            key = field
    if "Package" in stanza:
        packages[stanza["Package"]] = stanza
    return packages


def download(url, dest, sha256=None):
    if os.path.exists(dest):
        if sha256 is None or sha256_file(dest) == sha256:
            print("cached", os.path.basename(dest))
            return
        os.unlink(dest)
    print("get   ", os.path.basename(dest))
    urllib.request.urlretrieve(url, dest)
    if sha256 and sha256_file(dest) != sha256:
        os.unlink(dest)
        raise SystemExit("SHA256 mismatch for " + dest)


def sha256_file(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for block in iter(lambda: handle.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def main():
    if len(sys.argv) < 4:
        raise SystemExit(__doc__)
    suite, dest_dir = sys.argv[1], sys.argv[2]
    wanted = sys.argv[3:]
    os.makedirs(dest_dir, exist_ok=True)

    index_xz = os.path.join(dest_dir, "Packages.xz")
    index = os.path.join(dest_dir, "Packages")
    if not os.path.exists(index_xz):
        print("get    Packages.xz")
        urllib.request.urlretrieve(INDEX_URL.format(suite=suite), index_xz)
    with lzma.open(index_xz) as source, open(index, "wb") as target:
        target.write(source.read())

    packages = parse_index(index)
    missing = [name for name in wanted if name not in packages]
    if missing:
        raise SystemExit("not in " + suite + "/main: " + ", ".join(missing))

    selected = []
    for name in wanted:
        entry = packages[name]
        url = BASE + "/" + entry["Filename"]
        dest = os.path.join(dest_dir, os.path.basename(entry["Filename"]))
        download(url, dest, entry.get("SHA256"))
        selected.append(name + "\t" + entry["Version"])

    # Name/version pairs for live/filesystem.packages in the ISO.
    with open(os.path.join(dest_dir, "selected.tsv"), "w") as handle:
        handle.write("\n".join(selected) + "\n")


if __name__ == "__main__":
    main()
