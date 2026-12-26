#!/usr/bin/env bash
set -euo pipefail

DEVICE="${1:-whyred}"
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="$REPO_ROOT/out/$DEVICE"

KERNEL="$OUT_DIR/Image.gz"
DTB=$(ls "$OUT_DIR"/*"$DEVICE"*.dtb 2>/dev/null | head -n1)
INITRAMFS="$OUT_DIR/initramfs.cpio.gz"
BOOT_IMG="$OUT_DIR/boot.img"

if [[ ! -f "$KERNEL" || ! -f "$DTB" || ! -f "$INITRAMFS" ]]; then
    echo "ERROR: The file is incomplete at $OUT_DIR"
    echo "Make sure Image.gz, *${DEVICE}*.dtb, and initramfs.cpio.gz are already there."
    exit 1
fi

# Append the DTB to the end of Image.gz (standard for older Android bootloaders)
cat "$KERNEL" "$DTB" > "$OUT_DIR/Image.gz-dtb"

# Default parameter for sdm636/whyred
CMDLINE="${CMDLINE:-console=ttyMSM0,115200n8 earlycon=msm_serial_dm,0xc1b0000 clk_ignore_unused pd_ignore_unused}"

mkbootimg \
    --kernel "$OUT_DIR/Image.gz-dtb" \
    --ramdisk "$INITRAMFS" \
    --cmdline "$CMDLINE" \
    --base 0x00000000 \
    --kernel_offset 0x00008000 \
    --ramdisk_offset 0x01000000 \
    --tags_offset 0x00000100 \
    --pagesize 4096 \
    -o "$BOOT_IMG"

echo "Done! -> $BOOT_IMG ($(du -h "$BOOT_IMG" | cut -f1))"