#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/board.sh
. "${SCRIPT_DIR}/lib/board.sh"

die() {
  echo "error: $*" >&2
  exit 1
}

usage() {
  cat <<'EOF'
Usage:
  scripts/pack-raw-disk-img.sh <bootloader.bin> <boot.img> <output.img>

Create a raw eMMC image for rkdeveloptool:
  rkdeveloptool wl 0x0 <output.img>

The bootloader block is copied as-is. For WXY/OECT rk3566 boards this keeps
the closed-source SPL/U-Boot verified boot chain intact.

Optional environment variables:
  BOOT_START_SECTOR  Start LBA of boot partition (default: 32768)
  BOOT_PART_SIZE     Size of boot partition (default: 32M)
  RAW_IMAGE_SIZE     Total raw disk image size (default: 128M)
  EXTRA_PARTS        'name:size[,name:size...]' GPT partitions after boot
                     (default: userdata:0)
EOF
}

if [ "$#" -ne 3 ]; then
  usage >&2
  exit 2
fi

BOOTLOADER="$1"
BOOT_IMG="$2"
OUTPUT="$3"
BOOT_START_SECTOR="${BOOT_START_SECTOR:-32768}"
BOOT_PART_SIZE="${BOOT_PART_SIZE:-32M}"
IMAGE_SIZE="${RAW_IMAGE_SIZE:-128M}"
EXTRA_PARTS="${EXTRA_PARTS:-userdata:0}"

[ -r "$BOOTLOADER" ] || die "$BOOTLOADER is missing"
[ -r "$BOOT_IMG" ] || die "$BOOT_IMG is missing"
need_cmd sgdisk
need_cmd dd
need_cmd truncate
need_cmd gzip
need_cmd stat

# Bounds validation to prevent silent partition corruption.
BOOT_START_BYTES=$((BOOT_START_SECTOR * 512))
BOOT_PART_BYTES="$(parse_size_bytes "$BOOT_PART_SIZE")"
IMAGE_BYTES="$(parse_size_bytes "$IMAGE_SIZE")"
BOOTLOADER_BYTES="$(stat -c%s "$BOOTLOADER")"
BOOT_IMG_BYTES="$(stat -c%s "$BOOT_IMG")"
GPT_BACKUP_RESERVE=$((34 * 512))

if [ "$BOOTLOADER_BYTES" -gt "$BOOT_START_BYTES" ]; then
  die "bootloader ($BOOTLOADER_BYTES B) overlaps boot partition start ($BOOT_START_BYTES B at sector $BOOT_START_SECTOR)"
fi
if [ "$BOOT_IMG_BYTES" -gt "$BOOT_PART_BYTES" ]; then
  die "boot image ($BOOT_IMG_BYTES B) exceeds BOOT_PART_SIZE ($BOOT_PART_SIZE = $BOOT_PART_BYTES B)"
fi
if [ $((BOOT_START_BYTES + BOOT_PART_BYTES + GPT_BACKUP_RESERVE)) -gt "$IMAGE_BYTES" ]; then
  die "RAW_IMAGE_SIZE ($IMAGE_SIZE = $IMAGE_BYTES B) is too small for boot partition + GPT"
fi

mkdir -p "$(dirname "$OUTPUT")"
rm -f "$OUTPUT"
truncate -s "$IMAGE_SIZE" "$OUTPUT"

dd if="$BOOTLOADER" of="$OUTPUT" bs=4M conv=notrunc status=none

sgdisk --clear \
  --set-alignment=1 \
  --new=1:"$BOOT_START_SECTOR":+"$BOOT_PART_SIZE" \
  --typecode=1:0700 \
  --change-name=1:boot \
  "$OUTPUT" >/dev/null 2>/dev/null

if [ -n "$EXTRA_PARTS" ]; then
  part_num=2
  IFS=',' read -r -a parts <<< "$EXTRA_PARTS"
  for part in "${parts[@]}"; do
    name="${part%%:*}"
    size="${part#*:}"
    [ -n "$name" ] || die "empty extra partition name"
    [ "$name" != "$size" ] || die "missing size for extra partition $name"

    if [ "$size" = "0" ] || [ "$size" = "grow" ]; then
      end=0
    else
      end="+$size"
    fi

    sgdisk \
      --new="$part_num":0:"$end" \
      --typecode="$part_num":8300 \
      --change-name="$part_num":"$name" \
      "$OUTPUT" >/dev/null 2>/dev/null
    part_num=$((part_num + 1))
  done
fi

dd if="$BOOT_IMG" of="$OUTPUT" bs=512 seek="$BOOT_START_SECTOR" conv=notrunc status=none
sgdisk --verify "$OUTPUT" >/dev/null
gzip -c -n "$OUTPUT" > "$OUTPUT.gz"

echo "$OUTPUT"
