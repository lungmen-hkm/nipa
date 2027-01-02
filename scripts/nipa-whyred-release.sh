#!/usr/bin/env bash
# Assemble the flashable whyred artifacts and tutorial into one directory.
#
# Usage: scripts/nipa-whyred-release.sh [output_dir]
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK_DIR="${REPO_ROOT}/work/xiaomi/whyred"
OUT_DIR="${1:-${REPO_ROOT}/out/whyred/flashable}"

[[ -f "${WORK_DIR}/boot.img" ]] || { echo "missing ${WORK_DIR}/boot.img" >&2; exit 1; }
[[ -f "${WORK_DIR}/nipa-data.img" ]] || { echo "missing ${WORK_DIR}/nipa-data.img" >&2; exit 1; }
[[ -f "${REPO_ROOT}/docs/flashing-whyred.md" ]] || { echo "missing flashing-whyred.md" >&2; exit 1; }

mkdir -p "$OUT_DIR"
rm -f "${OUT_DIR}/boot.img" "${OUT_DIR}/nipa-data.sparse.img" \
      "${OUT_DIR}/dummy.img" "${OUT_DIR}/SHA256SUMS" "${OUT_DIR}/README.md"

cp "${WORK_DIR}/boot.img" "${OUT_DIR}/boot.img"
"${REPO_ROOT}/scripts/nipa-whyred-make-sparse.sh" \
    "${WORK_DIR}/nipa-data.img" "${OUT_DIR}/nipa-data.sparse.img"
rm -f "${OUT_DIR}/nipa-data.sparse.img.sha256"
# Xiaomi ARB bypass: flashing this 8 KiB zero image to antirbpass unlocks
# fastboot writes for the current fastboot session on whyred.
dd if=/dev/zero of="${OUT_DIR}/dummy.img" bs=8K count=1 status=none
cp "${REPO_ROOT}/docs/flashing-whyred.md" "${OUT_DIR}/README.md"

(
    cd "$OUT_DIR"
    sha256sum boot.img nipa-data.sparse.img dummy.img > SHA256SUMS
)

cat > "${OUT_DIR}/FLASH.txt" <<'EOF'
Nipa immutable image for Xiaomi Redmi Note 5 Pro (whyred)
=========================================================

Files:
  dummy.img                -> fastboot flash antirbpass dummy.img (ARB bypass)
  boot.img                 -> fastboot flash boot boot.img
  nipa-data.sparse.img     -> fastboot flash userdata nipa-data.sparse.img
  SHA256SUMS               -> sha256sum -c SHA256SUMS
  README.md                -> full backup/migration/flashing tutorial

Quick flash (after completing the backup in README.md and verifying the
device serial with `fastboot devices`):

  fastboot flash antirbpass dummy.img
  fastboot flash boot boot.img
  fastboot flash userdata nipa-data.sparse.img
  fastboot reboot

The antirbpass bypass must be flashed once per fastboot session; otherwise
whyred can reject writes with `Anti-rollback check failed`.

Only flash `boot` and `userdata`. The flashable userdata image is a small
3 GiB bootstrap ext4 store (to stay below whyred fastboot's 4 GiB sparse-write
limit) containing both immutable rootfs slots plus persistent /data. On first
boot, nipa-grow-store.service expands it online to the full ~51.4 GiB
userdata partition. Swap is enabled on /dev/zram1. The full tutorial,
including backup, data migration, first-boot verification, 51 GiB storage
checks and rollback, is in README.md.
EOF

ls -lh "${OUT_DIR}" >&2
cat "${OUT_DIR}/SHA256SUMS"
