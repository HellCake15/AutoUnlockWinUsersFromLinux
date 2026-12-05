# How to build the project and the HellCake15 live image

Tested target: **Debian 13 (trixie), amd64**, but the ISO build itself is
distribution-independent and works rootless on Arch, Debian, Ubuntu and
similar x86_64 systems.

Two independent things live in this repository:

| Path | What it is |
|------|------------|
| `Program.cs`, `chntpw.csproj` | The C# CLI (runs on any Linux with .NET 10) |
| `tool/` | Build scripts, the live-image overlays and the ISO builder |
| `tool/live-overlay/` | Files copied into the live root filesystem |
| `tool/live-overlay-iso/` | Boot menus, GRUB theme and splash copied into the ISO |

---

## 1. Build the C# program

The program is a normal .NET 10 console app, no distribution specifics.

```bash
# Debian does not ship .NET in its own repositories
curl -fsSL https://dot.net/v1/dotnet-install.sh -o /tmp/dotnet-install.sh
chmod +x /tmp/dotnet-install.sh
/tmp/dotnet-install.sh --channel 10.0 --install-dir "$HOME/.dotnet"
export PATH="$HOME/.dotnet:$PATH"

cd /path/to/chntpw
dotnet build -c Release

# One self-contained file, no .NET runtime needed on the target machine:
dotnet publish -c Release -r linux-x64 --self-contained true \
    -p:PublishAot=false -p:PublishSingleFile=true \
    -p:StripSymbols=true -o dist/
# -> dist/chntpw
```

Runtime dependencies on the **target** machine (they are C programs, they stay
system packages; there is no NuGet replacement):

```bash
sudo apt-get install ntfs-3g chntpw util-linux
sudo ./dist/chntpw
```

On a live system the program prints the right install command itself when a
tool is missing.

---

## 2. Build the HellCake15 live ISO

The image is a **console-only** remaster of Debian's official
`debian-live-13.8.0-amd64-standard.iso`. No desktop, no installer, root
autologin on tty1, and the HellCake15 menu starts automatically.

### 2.1 Requirements (no sudo)

```bash
curl bsdtar unsquashfs mksquashfs python3 sha256sum
```

* `bsdtar` — libarchive (`libarchive-tools` on Debian, `libarchive` on Arch);
* `unsquashfs` / `mksquashfs` — `squashfs-tools`;
* `xorriso` — optional: if missing, the script downloads a pinned private
  build from `archive.archlinux.org` into `~/.cache/hellcake15-live`;
* `.NET 10 SDK` — see section 1.

On Debian 13:

```bash
sudo apt-get install curl libarchive-tools squashfs-tools xorriso python3
```

### 2.2 Build

```bash
./tool/build-live-iso.sh
```

Output:

```
dist/HellCake15-Live-13.8.0-amd64.iso
dist/HellCake15-Live-13.8.0-amd64.iso.sha256
```

The first run downloads the ~1.9 GB Debian image, the extra Debian packages
and unpacks everything (about 6 GB in `~/.cache/hellcake15-live`). An xz
squashfs of ~1.3 GB is produced, so a build takes roughly 5–15 minutes on a
modern CPU. Later runs reuse the downloaded base image and packages.

Useful options:

```bash
./tool/build-live-iso.sh --clean          # discard iso-root/, rootfs/ and app/
./tool/build-live-iso.sh --output ~/isos  # also copy the ISO elsewhere
HELLCAKE15_WORK_DIR=/mnt/build ./tool/build-live-iso.sh   # another workspace
```

### 2.3 What the script does

1. Downloads Debian's console-only `standard` live image and verifies its
   pinned SHA256.
2. Extracts the ISO (`bsdtar`) and its `filesystem.squashfs`
   (`unsquashfs`), rootless.
3. Adds `chntpw`, `ntfs-3g`, `libntfs-3g89t64`, `fuse3` and `libfuse3-4`
   from `deb.debian.org` (`trixie/main`), checks their SHA256 and registers
   them in the dpkg database so `dpkg -l` works inside the image.
4. Publishes the C# program as a single self-contained file and installs it
   as `/usr/local/bin/hellcake15-winunlock`.
5. Copies the branding overlay: `/etc/issue`, `/etc/motd`, the cyan
   `HellCake15@live` shell prompt, `hellcake15-menu`, `help-live`,
   `winpass-unlock`, root autologin for tty1 and ttyS0.
6. Replaces the boot menus (isolinux and GRUB): HellCake15 entries for
   normal, NVIDIA-safe (`nomodeset`) and serial-console boot, with a custom
   GRUB theme and splash.
7. Drops Debian's installer payload (`pool/`, `install/`, `dists/`,
   `firmware/`) — only the live system stays.
8. Repacks the squashfs with xz/128 KiB blocks (matches Debian's layout) and
   builds one hybrid ISO with xorriso: BIOS El Torito, UEFI El Torito, MBR,
   GPT and APM, so it boots from USB on old and new firmware.

### 2.4 Write to USB

```bash
lsblk                                   # find the stick, e.g. /dev/sdb
sudo dd if=dist/HellCake15-Live-13.8.0-amd64.iso of=/dev/sdb \
        bs=4M status=progress oflag=sync
```

The ISO is hybrid: it boots from USB on BIOS and UEFI, and from CD/DVD.
Debian's signed `shim`/`GRUB` inside `boot/grub/efi.img` are left untouched,
so Secure Boot normally keeps working; if a particular firmware still refuses
the medium, disable Secure Boot.

---

## 3. Using the live medium

1. Boot the stick. The console logs in as `root` automatically and starts the
   HellCake15 menu.
2. `[1] Reset a Windows password` runs the C# tool: it finds NTFS partitions,
   lists local accounts with RID/role/state, clears the chosen password and
   can explicitly deal with a hibernated volume.
3. `[2]` runs the pure-POSIX shell fallback (`winpass-unlock`). It never
   deletes `hiberfil.sys`; on a dirty volume it only lists accounts.
4. `[4]` shows disks, the squashfs mount and the installed tool versions;
   `[5]` opens the built-in help; `[3]`/`[q]` give a root shell.

### Hibernation / Fast Startup

If Windows was hibernated or shut down with Fast Startup, the NTFS volume is
"dirty". The C# tool explains the situation and offers
`ntfs-3g -o rw,remove_hiberfile` with an explicit confirmation. That deletes
`hiberfil.sys` and permanently discards the suspended Windows session.

Correct order of actions without data loss:

* shut Windows down fully (Shift + Shut down), **or**
* disable Fast Startup (`powercfg /h off` as administrator), **or**
* use the C# tool's confirmed `remove_hiberfile` fallback if the session does
  not matter.

### NVIDIA / graphics

The image is a plain text console and uses the kernel framebuffer. Debian's
firmware packages for NVIDIA are included. If a very new GPU leaves the screen
black, reboot and pick **“safe graphics (NVIDIA)”** — it adds `nomodeset`.
There is also a **serial console** entry (`ttyS0,115200`) for servers.

---

## 4. Troubleshooting

| Symptom | Cause / fix |
|---------|-------------|
| `dotnet: command not found` / no 10.x SDK | install the .NET 10 SDK (section 1) |
| `build check failed: /usr/sbin/chntpw is missing` | package download failed; delete `~/.cache/hellcake15-live/debs` and rerun |
| `SHA256 mismatch` for the base image | the mirror changed or the download is corrupt; remove the `.iso` in the cache and rerun |
| `xorriso does not start` | install `xorriso` from your distribution |
| ISO does not boot from USB on BIOS | write with `dd` as shown, not by copying the file to a FAT stick |
| screen stays black on a new GPU | choose the NVIDIA-safe boot entry (`nomodeset`) |
| `No Windows system partition found` | the disk is already mounted, or Windows is on a BitLocker volume (decrypt/unlock first) |
| `Cannot mount ... NTFS is either inconsistent` | hibernated / fast-started Windows — see section 3 |
