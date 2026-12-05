#!/usr/bin/env bash
# HellCake15 Live Console ISO builder.
#
# Remasters Debian's official console-only live image (standard flavour)
# without root and without live-build: the ISO is extracted with bsdtar, the
# squashfs is unpacked, the Windows password tools, the self-contained C#
# utility and the HellCake15 branding are added, and everything is packed
# back into a hybrid BIOS+UEFI ISO with xorriso.
#
# The result boots on BIOS and UEFI machines. It is a plain text console,
# autologs in as root and starts the HellCake15 menu. The NVIDIA-safe boot
# entry adds nomodeset for GPUs where the in-kernel driver does not come up.
#
# Requirements (all user-level, no sudo):
#   curl, bsdtar (libarchive), squashfs-tools, xorriso, python3,
#   .NET 10 SDK  ->  https://dot.net/v1/dotnet-install.sh --channel 10.0
#
#   ./build-live-iso.sh                    # -> dist/HellCake15-Live-13.8.0-amd64.iso
#   ./build-live-iso.sh --clean            # drop iso-root/rootfs/app first
#   ./build-live-iso.sh --output ~/isos    # copy the ISO somewhere else too
#
# Environment overrides: DEBIAN_VERSION, BASE_ISO_URL, BASE_ISO_SHA256,
# SUITE, VOLUME_ID, HELLCAKE15_WORK_DIR, HELLCAKE15_OUTPUT_DIR, XORRISO.
set -euo pipefail

DEBIAN_VERSION="${DEBIAN_VERSION:-13.8.0}"
SUITE="${SUITE:-trixie}"
VOLUME_ID="${VOLUME_ID:-HELLCAKE15_LIVE}"
BASE_ISO_NAME="debian-live-${DEBIAN_VERSION}-amd64-standard.iso"
BASE_ISO_URL="${BASE_ISO_URL:-https://cdimage.debian.org/debian-cd/current-live/amd64/iso-hybrid/${BASE_ISO_NAME}}"
DEFAULT_ISO_SHA256="fc9822eea307a45ad3ff0ab4649c977658710c681cadbf2ae5efef4347c67394"
BASE_ISO_SHA256="${BASE_ISO_SHA256:-$DEFAULT_ISO_SHA256}"
IMAGE_NAME="HellCake15-Live-${DEBIAN_VERSION}-amd64.iso"

# Packages missing from Debian's standard live image that this project needs.
EXTRA_PACKAGES=(chntpw ntfs-3g libntfs-3g89t64 fuse3 libfuse3-4)

# Used only when xorriso is not installed on the build machine.
XORRISO_PACKAGES=(
    "libisoburn-1.5.8.2-1"
    "libisofs-1.5.8.2-2"
    "libburn-1.5.8-1"
)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
WORK_DIR="${HELLCAKE15_WORK_DIR:-$HOME/.cache/hellcake15-live}"
OUTPUT_DIR="${HELLCAKE15_OUTPUT_DIR:-$PROJECT_DIR/dist}"
ISO_ROOT="$WORK_DIR/iso-root"
ROOTFS="$WORK_DIR/rootfs"
DEB_DIR="$WORK_DIR/debs"
APP_DIR="$WORK_DIR/app"
CLEAN=0

while [ $# -gt 0 ]; do
    case "$1" in
        --output) OUTPUT_DIR="${2:?--output needs a directory}"; shift 2 ;;
        --clean)  CLEAN=1; shift ;;
        -h|--help) sed -n '2,26p' "$0"; exit 0 ;;
        *) echo "Unknown option: $1" >&2; exit 2 ;;
    esac
done

log()  { printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m%s\033[0m\n' "$*"; }
die()  { printf '\033[1;31mERROR: %s\033[0m\n' "$*" >&2; exit 1; }

[ "$(uname -m)" = "x86_64" ] || die "This script builds an amd64 image and expects an x86_64 host."
[ "$(id -u)" -ne 0 ] || warn "Running as root works, but root is not needed; files are owned by root anyway."

for tool in curl bsdtar unsquashfs mksquashfs sha256sum python3 tar find xargs dd; do
    command -v "$tool" >/dev/null 2>&1 || die "$tool is missing. Install the packages listed at the top of this script."
done
command -v dotnet >/dev/null 2>&1 || die "dotnet is missing. Install the .NET 10 SDK, see https://dot.net/v1/dotnet-install.sh"
dotnet --list-sdks 2>/dev/null | grep -q '^10\.' || die "A .NET 10 SDK is required (dotnet --list-sdks)."

mkdir -p "$WORK_DIR" "$OUTPUT_DIR"

if [ "$CLEAN" -eq 1 ]; then
    log "Cleaning previous unpacked trees"
    rm -rf "$ISO_ROOT" "$ROOTFS" "$APP_DIR"
fi

# ---------------------------------------------------------------------------
# 1. Base ISO.
log "Base image: $BASE_ISO_NAME"
BASE_ISO="$WORK_DIR/$BASE_ISO_NAME"
if [ "$DEBIAN_VERSION" != "13.8.0" ] && [ "$BASE_ISO_SHA256" = "$DEFAULT_ISO_SHA256" ]; then
    warn "DEBIAN_VERSION changed but BASE_ISO_SHA256 still points at 13.8.0; skipping checksum."
    BASE_ISO_SHA256=""
fi
if [ ! -f "$BASE_ISO" ]; then
    curl -fL --retry 3 -o "$BASE_ISO.part" "$BASE_ISO_URL"
    mv -f "$BASE_ISO.part" "$BASE_ISO"
fi
if [ -n "$BASE_ISO_SHA256" ]; then
    printf '%s  %s\n' "$BASE_ISO_SHA256" "$BASE_ISO" | sha256sum -c -
else
    warn "No SHA256 pinned for the base image."
fi

# ---------------------------------------------------------------------------
# 2. xorriso (the system one when available, otherwise a private copy).
XORRISO="${XORRISO:-}"
if [ -z "$XORRISO" ]; then
    if command -v xorriso >/dev/null 2>&1; then
        XORRISO="$(command -v xorriso)"
    else
        log "Fetching a private xorriso build into $WORK_DIR/tools-iso"
        ISO_TOOLS="$WORK_DIR/tools-iso"
        mkdir -p "$ISO_TOOLS" "$WORK_DIR/tools-iso-pkgs"
        for package in "${XORRISO_PACKAGES[@]}"; do
            letter="${package:0:1}"
            file="$package-x86_64.pkg.tar.zst"
            dest="$WORK_DIR/tools-iso-pkgs/$file"
            [ -f "$dest" ] || curl -fL --retry 3 -o "$dest" \
                "https://archive.archlinux.org/packages/$letter/$package/$file"
            bsdtar -xf "$dest" -C "$ISO_TOOLS"
        done
        export LD_LIBRARY_PATH="$ISO_TOOLS/usr/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
        XORRISO="$ISO_TOOLS/usr/bin/xorriso"
    fi
fi
"$XORRISO" -version >/dev/null 2>&1 || die "xorriso does not start: $XORRISO"

# ---------------------------------------------------------------------------
# 3. Debian tools that the standard live image lacks.
log "Downloading extra Debian packages ($SUITE)"
python3 "$SCRIPT_DIR/tools/fetch-debs.py" "$SUITE" "$DEB_DIR" "${EXTRA_PACKAGES[@]}"

# ---------------------------------------------------------------------------
# 4. Unpack the ISO and its root filesystem.
log "Extracting the ISO and squashfs (about 5 GB of temporary files)"
rm -rf "$ISO_ROOT" "$ROOTFS"
mkdir -p "$ISO_ROOT"
bsdtar -xf "$BASE_ISO" -C "$ISO_ROOT"
chmod -R u+w "$ISO_ROOT"
unsquashfs -q -d "$ROOTFS" "$ISO_ROOT/live/filesystem.squashfs"
chmod -R u+w "$ROOTFS"

log "Installing the extra packages into the live root"
for deb in "$DEB_DIR"/*.deb; do
    bsdtar -xOf "$deb" data.tar.xz | tar -xJ -C "$ROOTFS"
done
python3 "$SCRIPT_DIR/tools/register-debs.py" "$ROOTFS" "$DEB_DIR"

# ---------------------------------------------------------------------------
# 5. Build the C# utility as one self-contained file.
log "Publishing the C# utility (self-contained, no .NET needed in the image)"
dotnet publish "$PROJECT_DIR/chntpw.csproj" \
    -c Release -r linux-x64 --self-contained true \
    -p:PublishAot=false -p:PublishSingleFile=true -p:StripSymbols=true \
    -o "$APP_DIR"

# ---------------------------------------------------------------------------
# 6. Branding, menu and tools.
log "Applying the HellCake15 overlay"
cp -a "$SCRIPT_DIR/live-overlay/." "$ROOTFS/"
cp -a "$SCRIPT_DIR/live-overlay-iso/." "$ISO_ROOT/"
install -m 0755 "$APP_DIR/chntpw" "$ROOTFS/usr/local/bin/hellcake15-winunlock"
install -m 0755 "$SCRIPT_DIR/winpass-unlock.sh" "$ROOTFS/usr/local/bin/winpass-unlock"
chmod 0755 \
    "$ROOTFS/usr/local/bin/hellcake15" \
    "$ROOTFS/usr/local/bin/hellcake15-menu" \
    "$ROOTFS/usr/local/bin/help-live" \
    "$ROOTFS/usr/local/bin/winpass-unlock" \
    "$ROOTFS/usr/local/bin/hellcake15-winunlock"

for path in usr/sbin/chntpw usr/bin/ntfs-3g usr/bin/fusermount3 \
            usr/local/bin/hellcake15-winunlock usr/local/bin/hellcake15-menu; do
    [ -e "$ROOTFS/$path" ] || die "build check failed: /$path is missing"
done
bash -n "$ROOTFS/usr/local/bin/hellcake15-menu"
sh -n "$ROOTFS/usr/local/bin/winpass-unlock"

# ---------------------------------------------------------------------------
# 7. Drop the Debian installer payload; only the live system is kept.
log "Trimming the installer from the ISO tree"
rm -rf "$ISO_ROOT/install" "$ISO_ROOT/pool" "$ISO_ROOT/pool-udeb" \
       "$ISO_ROOT/dists" "$ISO_ROOT/firmware" "$ISO_ROOT/debian" "$ISO_ROOT/efi.img"

printf 'HellCake15 Live Console %s (based on Debian GNU/Linux %s)\n' \
    "$DEBIAN_VERSION" "$SUITE" > "$ISO_ROOT/.disk/info"
if ! grep -q '^chntpw' "$ISO_ROOT/live/filesystem.packages" 2>/dev/null; then
    cat "$DEB_DIR/selected.tsv" >> "$ISO_ROOT/live/filesystem.packages"
fi
du -sb "$ROOTFS" | cut -f1 > "$ISO_ROOT/live/filesystem.size"

# ---------------------------------------------------------------------------
# 8. Pack the root filesystem (xz, 128 KiB blocks, same as Debian).
log "Creating filesystem.squashfs"
rm -f "$ISO_ROOT/live/filesystem.squashfs"
mksquashfs "$ROOTFS" "$ISO_ROOT/live/filesystem.squashfs" \
    -comp xz -b 131072 -noappend -all-root -no-progress

log "Regenerating the medium checksums"
(
    cd "$ISO_ROOT"
    find . -type f \
        ! -path './md5sum.txt' ! -path './sha256sum.txt' \
        ! -path './md5sum.README' ! -path './sha256sum.README' \
        ! -path './isolinux/boot.cat' ! -path './isolinux/isolinux.bin' \
        -print0 | LC_ALL=C sort -z | xargs -0 md5sum > md5sum.txt
    find . -type f \
        ! -path './md5sum.txt' ! -path './sha256sum.txt' \
        ! -path './md5sum.README' ! -path './sha256sum.README' \
        ! -path './isolinux/boot.cat' ! -path './isolinux/isolinux.bin' \
        -print0 | LC_ALL=C sort -z | xargs -0 sha256sum > sha256sum.txt
)

# ---------------------------------------------------------------------------
# 9. Hybrid BIOS+UEFI ISO. The MBR code is taken from Debian's own image,
#    so the USB layout is identical to the official one.
log "Building the hybrid ISO"
dd if="$BASE_ISO" of="$WORK_DIR/isohdpfx.bin" bs=432 count=1 status=none
ISO_PATH="$WORK_DIR/$IMAGE_NAME"
"$XORRISO" -as mkisofs \
    -o "$ISO_PATH" \
    -V "$VOLUME_ID" \
    -J -joliet-long -r \
    -partition_offset 16 -partition_cyl_align on \
    -iso_mbr_part_type 0x00 --mbr-force-bootable \
    -isohybrid-mbr "$WORK_DIR/isohdpfx.bin" \
    -b isolinux/isolinux.bin -c isolinux/boot.cat \
    -no-emul-boot -boot-load-size 4 -boot-info-table \
    -eltorito-alt-boot -e boot/grub/efi.img -no-emul-boot \
    -isohybrid-gpt-basdat -isohybrid-apm-hfsplus -apm-block-size 2048 \
    "$ISO_ROOT"

"$XORRISO" -indev "$ISO_PATH" -report_el_torito plain 2>/dev/null |
    grep -q 'UEFI' || die "the resulting ISO has no UEFI El Torito entry"

cp -f "$ISO_PATH" "$OUTPUT_DIR/"
OUT_ISO="$OUTPUT_DIR/$IMAGE_NAME"
( cd "$OUTPUT_DIR" && sha256sum "$IMAGE_NAME" > "$IMAGE_NAME.sha256" )

log "Done"
echo "ISO:      $OUT_ISO"
echo "Checksum: $OUT_ISO.sha256"
echo
echo "Write it to a USB stick (this destroys the stick's contents):"
echo "  lsblk"
echo "  sudo dd if='$OUT_ISO' of=/dev/sdX bs=4M status=progress oflag=sync"
echo
echo "Notes:"
echo "  * BIOS and UEFI are both supported; Secure Boot should work because"
echo "    Debian's signed shim/GRUB inside efi.img are left untouched, but if"
echo "    a firmware refuses the medium, disable Secure Boot."
echo "  * NVIDIA cards normally use the kernel framebuffer. If the screen"
echo "    stays black, pick 'safe graphics (NVIDIA)' in the boot menu."
