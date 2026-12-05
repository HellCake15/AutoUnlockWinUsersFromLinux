#!/usr/bin/env python3
"""Register extra .deb files in an unsquashed live rootfs.

Usage: register-debs.py <rootfs> <deb-dir>

The live ISO is remastered without root and without dpkg, so the packages we
add are unpacked by hand. This script writes the matching dpkg metadata
(/var/lib/dpkg/status plus the .list/.md5sums files) so `dpkg -l` inside the
live system lists them as properly installed instead of "unknown".
"""

import hashlib
import io
import os
import re
import subprocess
import sys
import tarfile


def extract(deb, member):
    return subprocess.check_output(["bsdtar", "-xOf", deb, member])


def stanza_to_dict(text):
    entry = {}
    key = None
    for line in text.split("\n"):
        if line[:1] in " \t" and key:
            entry[key] += "\n" + line
        elif ": " in line:
            key, _, value = line.partition(": ")
            entry[key] = value
    return entry


def main():
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    rootfs, deb_dir = sys.argv[1], sys.argv[2]

    status_path = os.path.join(rootfs, "var/lib/dpkg/status")
    info_dir = os.path.join(rootfs, "var/lib/dpkg/info")
    os.makedirs(info_dir, exist_ok=True)

    with open(status_path, encoding="utf-8", errors="surrogateescape") as handle:
        status = handle.read()

    installed = set()
    for stanza in status.split("\n\n"):
        match = re.search(r"^Package: (\S+)", stanza, re.M)
        if match:
            installed.add(match.group(1))

    added = []
    for filename in sorted(os.listdir(deb_dir)):
        if not filename.endswith(".deb"):
            continue
        path = os.path.join(deb_dir, filename)
        control_tar = tarfile.open(fileobj=io.BytesIO(extract(path, "control.tar.xz")), mode="r:xz")
        data_tar = tarfile.open(fileobj=io.BytesIO(extract(path, "data.tar.xz")), mode="r:xz")
        control = control_tar.extractfile("./control").read().decode("utf-8")
        name = stanza_to_dict(control)["Package"]
        if name in installed:
            print("already registered:", name)
            continue

        lines = control.strip("\n").split("\n")
        new_stanza = ["Package: " + name, "Status: install ok installed"]
        new_stanza += [line for line in lines if not line.startswith("Package:")]
        status = status.rstrip("\n") + "\n\n" + "\n".join(new_stanza).strip("\n") + "\n"
        added.append(name)

        for member in control_tar.getmembers():
            if not member.isfile():
                continue
            base = os.path.basename(member.name)
            if not base:
                continue
            target = os.path.join(info_dir, name + "." + base)
            with open(target, "wb") as handle:
                handle.write(control_tar.extractfile(member).read())
            os.chmod(target, 0o755 if base in ("postinst", "preinst", "postrm", "prerm", "config") else 0o644)

        paths, sums = [], []
        for member in data_tar.getmembers():
            if member.name in (".", "./"):
                continue
            relative = member.name[2:] if member.name.startswith("./") else member.name
            paths.append("/" + relative)
            if member.isfile():
                handle = data_tar.extractfile(member)
                if handle is not None:
                    sums.append(hashlib.md5(handle.read()).hexdigest() + "  " + relative)
        with open(os.path.join(info_dir, name + ".list"), "w") as handle:
            handle.write("\n".join(sorted(set(paths))) + "\n")
        with open(os.path.join(info_dir, name + ".md5sums"), "w") as handle:
            handle.write("\n".join(sorted(sums)) + "\n")

    with open(status_path, "w", encoding="utf-8", errors="surrogateescape") as handle:
        handle.write(status.rstrip("\n") + "\n")
    print("registered:", ", ".join(added) if added else "(nothing new)")


if __name__ == "__main__":
    main()
