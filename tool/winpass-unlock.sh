#!/bin/sh
# Windows local-account password reset, runs inside the Debian Live image
# built by build-live-iso.sh. Pure POSIX sh + ntfs-3g + chntpw.
#
# Hibernated or fast-started Windows cannot be mounted read-write safely.
# This tool then only *lists* users and tells you what to do; it never
# touches hiberfil.sys, so a suspended Windows session is never destroyed
# silently.
set -u

export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
MNT=/mnt/windows

info() { printf '\n\033[1;36m%s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m%s\033[0m\n' "$*"; }
err()  { printf '\033[1;31m%s\033[0m\n' "$*"; }

banner() {
    printf '\033[1;36m%s\033[0m\n' '+---------------------------------------------------------------+'
    printf '\033[1;36m|\033[0m  _   _      _ _    ____      _        _ ____                  \033[1;36m|\033[0m\n'
    printf '\033[1;36m|\033[0m | | | | ___| | |  / ___|__ _| | _____/ | ___|                 \033[1;36m|\033[0m\n'
    printf '\033[1;36m|\033[0m | |_| |/ _ \\ | | | |   / _` | |/ / _ \\ |___ \\                 \033[1;36m|\033[0m\n'
    printf '\033[1;36m|\033[0m |  _  |  __/ | | | |__| (_| |   <  __/ |___) |                \033[1;36m|\033[0m\n'
    printf '\033[1;36m|\033[0m |_| |_|\\___|_|_|  \\____\\__,_|_|\\_\\___|_|____/                 \033[1;36m|\033[0m\n'
    printf '\033[1;36m|\033[0m                                                               \033[1;36m|\033[0m\n'
    printf '\033[1;36m|\033[0m   \033[1;35mHellCake15\033[0m  ::  Windows Password Unlock  (console live)     \033[1;36m|\033[0m\n'
    printf '\033[1;36m|\033[0m   \033[2mgithub.com/HellCake15/AutoUnlockWinUsersFromLinux\033[0m            \033[1;36m|\033[0m\n'
    printf '\033[1;36m%s\033[0m\n' '+---------------------------------------------------------------+'
    echo
}

[ "$(id -u)" -eq 0 ] || { err "Run as root."; exit 1; }
banner

# --------------------------------------------------------------------------
# 1. Find Windows partitions. lsblk is used when present; /sys is the
#    fallback, so the tool also works on a minimal system.
ntfs_partitions() {
    if command -v lsblk >/dev/null 2>&1; then
        lsblk -rpn -o PATH,FSTYPE,MOUNTPOINT 2>/dev/null |
            awk '$2 == "ntfs" && $3 == "" { print $1 }'
        return
    fi
    for dev in /sys/block/*; do
        name=$(basename "$dev")
        case "$name" in
            loop*|ram*|sr*|dm*|md*|zram*|nbd*) continue ;;
        esac
        # Whole disk carrying no partition table: /dev/sda itself is the volume.
        if [ ! -e "$dev/$name/partition" ]; then
            echo "/dev/$name"
        fi
        for part in "$dev"/"$name"*; do
            [ -e "$part/partition" ] || continue
            echo "/dev/$(basename "$part")"
        done
    done
}

domount() { ntfs-3g "$@" 2>/tmp/mount.err; }

unmount() {
    ntfs-3g -u "$MNT" 2>/dev/null || fusermount3 -u "$MNT" 2>/dev/null || umount "$MNT" 2>/dev/null
}

find_sam() {
    find "$MNT" -maxdepth 6 -ipath '*/system32/config/sam' -type f 2>/dev/null | head -n 1
}

# --------------------------------------------------------------------------
# 2. Listing and editing.
list_users() {
    chntpw -l "$1" </dev/null 2>/dev/null |
        sed -n 's/^| \([0-9a-fA-F]*\) *| \(.*\)  *| \(.*\)  *| \(.*\) *|$/0x\1|\2|\3|\4/p' |
        sed 's/ *$//'
}

show_users() {
    i=0
    printf '%-3s %-8s %-30s %-8s %s\n' "#" "RID" "USERNAME" "ROLE" "STATE"
    while IFS= read -r row; do
        [ -n "$row" ] || continue
        i=$((i + 1))
        rid=${row%%|*}; rest=${row#*|}
        name=${rest%%|*}; rest=${rest#*|}
        admin=${rest%%|*}; lock=${rest#*|}
        role="USER";   [ -n "$admin" ] && role="ADMIN"
        state="active"; { [ -n "$lock" ] && [ "$lock" != "*BLANK*" ]; } && state="disabled"
        printf '%-3s %-8s %-30s %-8s %s\n' "$i" "$rid" "$name" "$role" "$state"
    done
    echo "$i" > /tmp/user-count
}

# Prints "RID|username" for the n-th visible line.
pick_user() {
    list_users "$1" | sed -n "${2}p"
}

trap 'unmount' EXIT INT TERM

info "Searching for Windows partitions..."
part=""
for candidate in $(ntfs_partitions); do
    echo "  $candidate"
    mkdir -p "$MNT"
    if domount -o ro "$candidate" "$MNT"; then
        sam=$(find_sam)
        if [ -n "$sam" ] && [ -d "$MNT/Windows" ]; then
            part="$candidate"
            unmount
            break
        fi
        unmount
    else
        cat /tmp/mount.err >&2
    fi
done

if [ -z "$part" ]; then
    warn "No Windows system partition found."
    warn "If it is already mounted, unmount it and run this again."
    exit 1
fi

info "Using $part"
mkdir -p "$MNT"
rw=0
if domount -o rw "$part" "$MNT"; then
    rw=1
elif domount -o ro "$part" "$MNT"; then
    warn "The volume is hibernated or was shut down with Fast Startup,"
    warn "so it is opened READ-ONLY. Password changes are not possible"
    warn "without losing the suspended Windows session, so this tool"
    warn "will only list the accounts. To change a password, shut Windows"
    warn "down fully first (hold Shift while clicking Shut down), then"
    warn "boot this medium again."
else
    err "Cannot mount $part at all:"
    cat /tmp/mount.err >&2
    exit 1
fi

sam=$(find_sam)
[ -n "$sam" ] || { err "SAM hive not found."; exit 1; }

info "Local Windows accounts"
list_users "$sam" | show_users
count=$(cat /tmp/user-count)
[ "${count:-0}" -gt 0 ] || { err "No accounts could be parsed."; exit 1; }

if [ "$rw" -ne 1 ]; then
    exit 0
fi

printf '\nNumber of the account to reset (0 or Enter to quit): '
read -r choice
case "$choice" in
    ''|0) exit 0 ;;
    *[!0-9]*) err "Not a number."; exit 1 ;;
esac
[ "$choice" -le "$count" ] || { err "Out of range."; exit 1; }

row=$(pick_user "$sam" "$choice")
rid=$(printf '%s' "$row" | cut -d'|' -f1)
name=$(printf '%s' "$row" | cut -d'|' -f2 | sed 's/ *$//')

printf 'Clear the password for "%s" (RID %s)? [y/N] ' "$name" "$rid"
read -r confirm
case "$confirm" in y|Y|yes|YES) ;; *) echo "Cancelled."; exit 0 ;; esac

info "Clearing password (1 = clear, q = back, y = write SAM)"
out=$(printf '1\nq\ny\n' | chntpw -u "$rid" "$sam" 2>&1)
echo "$out" | tail -n 4

if echo "$out" | grep -qi "password cleared"; then
    sync
    info "Done. Boot Windows and log in as \"$name\" with an empty password."
else
    err "chntpw did not confirm the change. Output above."
    exit 1
fi
