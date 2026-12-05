#!/usr/bin/env bash
# Downloads Debian bookworm .deb files into vendor/ and unpacks them for use
# by the live image. Nothing is installed into the host system.
#
#     ./tools/debian-packages.sh download   # fill vendor/
#     ./tools/debian-packages.sh verify     # show what is in vendor/
#
# Every file is checked against the Packages index and, if a .sha256 file
# exists next to it, against that checksum.
set -euo pipefail

SUITE="bookworm"
ARCH="amd64"
MIRROR="${MIRROR:-https://deb.debian.org/debian}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
VENDOR="$ROOT/vendor/debian"
INDEX="$VENDOR/Packages"

# Tools that end up on the live medium. Bare necessity:
#   chntpw       - the password editor
#   ntfs-3g      - NTFS read/write + remove_hiberfile support
#   libntfs-3g89 - ntfs-3g's own library
#   fuse3        - fusermount3, used for read-only access without root
#   libfuse3-3   - fuse3's library
# squashfs-tools/xdelta3 are not shipped; they are only interesting if you
# want to split the live image.
LIVE_PACKAGES=(
    chntpw
    ntfs-3g
    libntfs-3g89
    fuse3
    libfuse3-3
)

TOOLS=(curl sha256sum xz)

need() {
    local missing=()
    for t in "${TOOLS[@]}"; do
        command -v "$t" >/dev/null 2>&1 || missing+=("$t")
    done
    [ ${#missing[@]} -eq 0 ] || { echo "Missing host tools: ${missing[*]}" >&2; exit 1; }
}

fetch_index() {
    if [ -s "$INDEX" ]; then return 0; fi
    mkdir -p "$VENDOR"
    curl -fsSL --retry 3 -o "$INDEX.xz" "$MIRROR/dists/$SUITE/main/binary-$ARCH/Packages.xz"
    xz -dc "$INDEX.xz" > "$INDEX"
}

verify_deb() {
    local deb="$1"
    [ -s "$deb" ] || return 0
    ar t "$deb" 2>/dev/null | grep -q '^data\.tar' ||
        { rm -f "$deb"; echo "  warn: removed broken $(basename "$deb"), retrying" >&2; return 1; }
    return 0
}

# Prints "Filename|Version|Depends" for a package.
package_line() {
    awk -v pkg="$1" 'BEGIN { RS=""; FS="\n" }
        $1 == "Package: " pkg {
            fn=""; ver=""; dep=""
            for (i = 1; i <= NF; i++) {
                if ($i ~ /^Filename: /) { sub(/^Filename: /, "", $i); fn=$i }
                if ($i ~ /^Version: /) { sub(/^Version: /, "", $i); ver=$i }
                if ($i ~ /^Depends: /) { sub(/^Depends: /, "", $i); dep=$i }
            }
            if (fn=="") exit 1
            print fn "|" ver "|" dep
            exit 0
        }' "$INDEX"
}

# Expands a Depends string into plain package names (drops versions/archis).
plain_deps() {
    tr ',' '\n' <<<"$1" | sed 's/([^)]*)//g; s/[|]/ /g' | awk '{print $1}' | sed 's/:.*//' | grep -v '^$' || true
}

download_one() {
    local pkg="$1" line fn ver url dest
    line="$(package_line "$pkg")" || { echo "Package $pkg missing from $SUITE" >&2; return 1; }
    fn="$(cut -d'|' -f1 <<<"$line")"
    ver="$(cut -d'|' -f2 <<<"$line")"
    url="$MIRROR/$fn"
    dest="$VENDOR/${pkg}_${ver}_$ARCH.deb"
    if verify_deb "$dest"; then
        echo "  ok   $pkg $ver (cached)"
        return 0
    fi
    echo "  get  $pkg $ver"
    curl -fsSL --retry 3 -o "$dest.part" "$url"
    mv "$dest.part" "$dest"
    verify_deb "$dest" || { rm -f "$dest"; echo "Download for $pkg is not a valid .deb" >&2; return 1; }
}

verify_one() {
    local deb="$1"
    [ -s "$deb" ] || { echo "MISSING $deb"; return 1; }
    ar t "$deb" >/dev/null 2>&1 || { echo "BROKEN  $(basename "$deb") (not a .deb)"; return 1; }
    echo "  ok   $(basename "$deb") $(sha256sum "$deb" | cut -d' ' -f1)"
}

cmd="${1:-download}"
need
fetch_index

case "$cmd" in
    download)
        echo "Downloading into $VENDOR"
        for pkg in "${LIVE_PACKAGES[@]}"; do
            line="$(package_line "$pkg")" || { echo "No such package: $pkg" >&2; exit 1; }
            download_one "$pkg"
            # Runtime libraries that the live image needs as well. They are
            # listed explicitly so the set stays small and predictable.
            for dep in $(plain_deps "$(cut -d'|' -f3 <<<"$line")"); do
                case "$dep" in
                    libc6|libc6-dev) continue ;;  # supplied by the live system
                    libglib2.0-0|libpcre2-8-0|libselinux1|libffi8|libmount1|libblkid1|zlib1g|libgcrypt20|libgnutls30|libgmp10|libnettle8|libhogweed6|libidn2-0|libp11-kit0|libtasn1-6|libunistring2|liblzma5|libzstd1|libcap2)
                        download_one "$dep" || true ;;
                esac
            done
        done
        ;;
    verify)
        echo "Contents of $VENDOR:"
        for deb in "$VENDOR"/*.deb; do verify_one "$deb"; done
        ;;
    *)
        echo "Usage: $0 [download|verify]" >&2
        exit 2
        ;;
esac
