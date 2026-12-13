#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# vc707/mkcard.sh DEVICE [--disk IMG] [--disk2 IMG] [--cd ISO] [--nvram IMG]
#                        [--disk-mb N] [--disk2-mb N] [--keep-disks] [--yes]
#
# Prepare an SD card for the VC707 (vc707/README.md "The SD card"): a DOS
# partition table whose four primary partitions are the machine's image
# slots, with the images given written into them.
#
#   1  the disk at SCSI ID 3   --disk IMG, or empty; --disk-mb N (default 4096)
#   2  the disk at SCSI ID 1   --disk2 IMG, or empty; --disk2-mb N (default 2048)
#   3  the CD-ROM at ID 6      --cd ISO (else 1 MB, empty)
#   4  the NVRAM               --nvram IMG (8192 bytes), else blank
#
# --keep-disks changes the CD only: partitions 1 and 2 of a card made by
# this script stay where and as they are, partition 3 is made anew for
# the --cd image (larger or smaller) and the NVRAM after it (blank, or
# --nvram).
#
# A partition is made at least as large as its image. EVERYTHING ON THE
# DEVICE IS LOST (with --keep-disks: the CD and the NVRAM). The device must be a whole removable disk with nothing
# mounted; the script shows it and asks before it writes (--yes: no
# question). Run it as root (sudo).
set -euo pipefail
DEV=""; DISK=""; DISK2=""; CD=""; NVRAM=""; DISK_MB=4096; DISK2_MB=2048; YES=0; KEEP=0
while [ $# -gt 0 ]; do
    case "$1" in
        --disk)     DISK="$2"; shift 2 ;;
        --disk2)    DISK2="$2"; shift 2 ;;
        --cd)       CD="$2"; shift 2 ;;
        --nvram)    NVRAM="$2"; shift 2 ;;
        --disk-mb)  DISK_MB="$2"; shift 2 ;;
        --disk2-mb) DISK2_MB="$2"; shift 2 ;;
        --keep-disks) KEEP=1; shift ;;
        --yes)      YES=1; shift ;;
        /dev/*)     DEV="$1"; shift ;;
        *) sed -n '3,25p' "$0" >&2; exit 2 ;;
    esac
done
[ -n "$DEV" ] || { sed -n '3,25p' "$0" >&2; exit 2; }
[ -b "$DEV" ] || { echo "$DEV is not a block device" >&2; exit 2; }
[ "$(lsblk -dno TYPE "$DEV")" = disk ] || { echo "$DEV is not a whole disk" >&2; exit 2; }
[ "$(lsblk -dno RM "$DEV" | tr -d ' ')" = 1 ] || { echo "$DEV is not removable: refusing" >&2; exit 2; }
if lsblk -no MOUNTPOINTS "$DEV" | grep -q .; then echo "$DEV has mounted partitions: unmount them first" >&2; exit 2; fi
for f in "$DISK" "$DISK2" "$CD" "$NVRAM"; do
    [ -z "$f" ] || [ -r "$f" ] || { echo "cannot read $f" >&2; exit 2; }
done
[ -z "$NVRAM" ] || [ "$(stat -c %s "$NVRAM")" = 8192 ] || { echo "$NVRAM is not 8192 bytes" >&2; exit 2; }

# an image into a partition, then read back from the card itself and
# compared. Both ways bypass the page cache (direct I/O, and the device's
# buffers dropped in between): a reader that loses writes while it resets
# still reports success, and a read-back out of the cache then compares
# the image with itself.
put() {
    udevadm settle 2>/dev/null || sleep 1
    dd if="$1" of="$2" bs=4M oflag=direct conv=fsync status=progress
    sync
    blockdev --flushbufs "$2"
    if dd if="$2" bs=4M iflag=direct status=none | cmp -n "$(stat -c %s "$1")" "$1" - ; then
        echo "$2: written and read back from the card"
    else
        echo "$2 does not read back as $1: the card or its reader lost the write" >&2
        exit 1
    fi
}

mb_of() {   # the megabytes a file needs, rounded up; $2 = the least
    local n=$2
    if [ -n "$1" ]; then
        local s=$(( ($(stat -c %s "$1") + 1048575) / 1048576 ))
        [ "$s" -gt "$n" ] && n=$s
    fi
    echo "$n"
}
part() { case "$DEV" in *[0-9]) echo "${DEV}p$1" ;; *) echo "$DEV$1" ;; esac; }
P1=$(mb_of "$DISK" "$DISK_MB"); P2=$(mb_of "$DISK2" "$DISK2_MB"); P3=$(mb_of "$CD" 1)
HAVE=$(( $(blockdev --getsize64 "$DEV") / 1048576 ))

if [ "$KEEP" = 1 ]; then
    # the two disks as the card has them; the CD from where it starts now
    [ -z "$DISK$DISK2" ] || { echo "--keep-disks takes no --disk or --disk2" >&2; exit 2; }
    DUMP=$(sfdisk -d "$DEV") || exit 1
    L1=$(echo "$DUMP" | grep "^$(part 1) ") ; L2=$(echo "$DUMP" | grep "^$(part 2) ")
    S3=$(echo "$DUMP" | sed -n "s|^$(part 3) *: *start= *\([0-9]*\),.*|\1|p")
    [ -n "$L1" ] && [ -n "$L2" ] && [ -n "$S3" ] || { echo "$DEV has no three partitions to keep" >&2; exit 2; }
    [ $(( S3 / 2048 + P3 + 2 )) -le "$HAVE" ] || { echo "$DEV is too small for the CD" >&2; exit 2; }
    echo "The card:"
    lsblk -o NAME,SIZE,RM,TRAN,MODEL,FSTYPE,LABEL "$DEV"
    echo "partitions 1 and 2 stay; will become: 3 CD ${P3} MB${CD:+ <- $CD}, 4 NVRAM${NVRAM:+ <- $NVRAM}"
    if [ "$YES" != 1 ]; then
        read -r -p "The CD and the NVRAM on $DEV will be lost. Type yes to go on: " a
        [ "$a" = yes ] || { echo "nothing written"; exit 1; }
    fi
    sfdisk -q "$DEV" <<SF
label: dos
${L1#*: }
${L2#*: }
start=${S3}, size=${P3}MiB, type=83
size=2048, type=da
SF
    partprobe "$DEV" 2>/dev/null || true
    udevadm settle 2>/dev/null || sleep 2
    for n in 3 4; do [ -b "$(part $n)" ] || { echo "no $(part $n) after partitioning" >&2; exit 1; }; done
    dd if=/dev/zero of="$(part 3)" bs=1M count=1 conv=fsync status=none
    dd if=/dev/zero of="$(part 4)" bs=512 count=2048 conv=fsync status=none
    [ -z "$CD" ]    || put "$CD" "$(part 3)"
    [ -z "$NVRAM" ] || put "$NVRAM" "$(part 4)"
    sync
    echo "done:"
    sfdisk -l "$DEV" | sed -n '/^Device/,$p'
    exit 0
fi

NEED=$(( P1 + P2 + P3 + 3 ))
[ "$NEED" -le "$HAVE" ] || { echo "$DEV has $HAVE MB, $NEED MB are needed" >&2; exit 2; }

echo "The card:"
lsblk -o NAME,SIZE,RM,TRAN,MODEL,FSTYPE,LABEL "$DEV"
echo "will become: 1 disk ${P1} MB${DISK:+ <- $DISK}, 2 disk ${P2} MB${DISK2:+ <- $DISK2}," \
     "3 CD ${P3} MB${CD:+ <- $CD}, 4 NVRAM${NVRAM:+ <- $NVRAM}"
if [ "$YES" != 1 ]; then
    read -r -p "Everything on $DEV will be lost. Type yes to go on: " a
    [ "$a" = yes ] || { echo "nothing written"; exit 1; }
fi

wipefs -q -a "$DEV"
sfdisk -q "$DEV" <<SF
label: dos
start=2048, size=${P1}MiB, type=83
size=${P2}MiB, type=83
size=${P3}MiB, type=83
size=2048, type=da
SF
partprobe "$DEV" 2>/dev/null || true
udevadm settle 2>/dev/null || sleep 2
for n in 1 2 3 4; do [ -b "$(part $n)" ] || { echo "no $(part $n) after partitioning" >&2; exit 1; }; done

# old file systems' first megabyte, then the images
for n in 1 2 3; do dd if=/dev/zero of="$(part $n)" bs=1M count=1 conv=fsync status=none; done
dd if=/dev/zero of="$(part 4)" bs=512 count=2048 conv=fsync status=none
[ -z "$DISK" ]  || put "$DISK"  "$(part 1)"
[ -z "$DISK2" ] || put "$DISK2" "$(part 2)"
[ -z "$CD" ]    || put "$CD"    "$(part 3)"
[ -z "$NVRAM" ] || put "$NVRAM" "$(part 4)"
sync
echo "done:"
sfdisk -l "$DEV" | sed -n '/^Device/,$p'
