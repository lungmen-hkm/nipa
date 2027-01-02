#!/usr/bin/env bash
# Convert a raw Nipa store image into a sparse image suitable for fastboot.
#
# Usage: scripts/nipa-whyred-make-sparse.sh <raw.img> [sparse.img]
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 ]]; then
    echo "Usage: $0 <raw.img> [sparse.img]" >&2
    exit 2
fi

RAW="$1"
if [[ ! -f "$RAW" ]]; then
    echo "ERROR: raw image not found: $RAW" >&2
    exit 1
fi
command -v img2simg >/dev/null 2>&1 || {
    echo "ERROR: img2simg is required (android-tools / android-sdk-libsparse-utils)" >&2
    exit 1
}

if [[ $# -eq 2 ]]; then
    OUT="$2"
else
    OUT="${RAW%.img}.sparse.img"
fi

PARTIAL="${OUT}.partial"
rm -f "$PARTIAL"
img2simg "$RAW" "$PARTIAL" 4096
mv -f "$PARTIAL" "$OUT"
chmod 0644 "$OUT"
sha256sum "$OUT" > "${OUT}.sha256"

echo "Sparse image ready: ${OUT}" >&2
ls -lh "$RAW" "$OUT" >&2
echo "Raw logical size: $(stat -c '%s' "$RAW") bytes" >&2
echo "Sparse file size: $(stat -c '%s' "$OUT") bytes" >&2
cat "${OUT}.sha256"
