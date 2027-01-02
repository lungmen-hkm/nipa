#!/bin/sh
# Expand the persistent Nipa store filesystem to fill the userdata partition.
#
# whyred fastboot has a sparse-writer limit below 4 GiB of expanded offsets,
# so the flashable store image is built small (3 GiB). On first boot this
# service grows the ext4 filesystem online to use the whole partition. It is
# idempotent and safe to run on every boot.
set -eu

DEV=""
i=0
while [ "$i" -lt 20 ]; do
    DEV="$(blkid -L nipa-data 2>/dev/null | head -n1 || true)"
    if [ -n "$DEV" ] && [ -b "$DEV" ]; then
        break
    fi
    i=$((i + 1))
    sleep 1
done

if [ -z "$DEV" ] || [ ! -b "$DEV" ]; then
    echo "nipa-grow-store: nipa-data block device not found; skipping" >&2
    exit 0
fi

PART_BYTES="$(blockdev --getsize64 "$DEV" 2>/dev/null || echo 0)"
BLOCK_SIZE="$(dumpe2fs -h "$DEV" 2>/dev/null | awk -F: '/^Block size:/ {gsub(/[[:space:]]/, "", $2); print $2; exit}' || true)"
BLOCK_COUNT="$(dumpe2fs -h "$DEV" 2>/dev/null | awk -F: '/^Block count:/ {gsub(/[[:space:]]/, "", $2); print $2; exit}' || true)"

case "$PART_BYTES" in ''|*[!0-9]*) PART_BYTES=0 ;; esac
case "$BLOCK_SIZE" in ''|*[!0-9]*) BLOCK_SIZE=0 ;; esac
case "$BLOCK_COUNT" in ''|*[!0-9]*) BLOCK_COUNT=0 ;; esac

if [ "$PART_BYTES" -le 0 ] || [ "$BLOCK_SIZE" -le 0 ] || [ "$BLOCK_COUNT" -le 0 ]; then
    echo "nipa-grow-store: could not determine filesystem size for $DEV; skipping" >&2
    exit 0
fi

FS_BYTES=$((BLOCK_COUNT * BLOCK_SIZE))
if [ "$PART_BYTES" -le "$FS_BYTES" ]; then
    echo "nipa-grow-store: $DEV already fills partition (${FS_BYTES} bytes)"
    exit 0
fi

echo "nipa-grow-store: growing $DEV from ${FS_BYTES} to ${PART_BYTES} bytes"
if resize2fs "$DEV"; then
    sync
    echo "nipa-grow-store: resize complete"
else
    echo "nipa-grow-store: resize2fs failed" >&2
    exit 1
fi
