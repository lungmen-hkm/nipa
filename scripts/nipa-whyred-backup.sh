#!/usr/bin/env bash
# Back up the persistent user data from a legacy (direct ext4) Nipa whyred.
#
# Usage:
#   SSH_PASS='<nipa password>' scripts/nipa-whyred-backup.sh nipa@10.15.19.1 out.tar.zst
#   scripts/nipa-whyred-backup.sh nipa@10.15.19.1 out.tar.zst   # key-based SSH
#
# The archive contains paths relative to / for /home, /root, /etc, /var,
# /cosmos-storage, /mnt, /opt, /srv and /usr/local. Volatile trees, the
# replaced OS (/usr), and kernel/boot files are excluded.
set -euo pipefail

if [[ $# -ne 2 ]]; then
    echo "Usage: [SSH_PASS=...] $0 <user@host> <output.tar.zst>" >&2
    exit 2
fi

TARGET="$1"
OUT="$2"
SSH_PORT="${SSH_PORT:-22}"
SSH_OPTS=(
    -o StrictHostKeyChecking=accept-new
    -o ConnectTimeout=10
    -o Compression=no
    -o ServerAliveInterval=10
    -o ServerAliveCountMax=6
    -o PreferredAuthentications=password,publickey
    -o PubkeyAuthentication=yes
)

command -v zstd >/dev/null 2>&1 || {
    echo "ERROR: zstd is required on the host" >&2
    exit 1
}

mkdir -p "$(dirname "$OUT")"
PARTIAL="${OUT}.partial"
rm -f "$PARTIAL"

# Container image layers under storage/overlay are huge, re-downloadable
# caches and are the tree where the legacy whyred repeatedly stalled. Keep
# container volumes/metadata (storage/volumes, overlay-containers, libpod).
REMOTE_TAR="tar --numeric-owner --xattrs --acls -C / -cf - \
--exclude='var/cache' --exclude='var/cache/*' \
--exclude='var/tmp' --exclude='var/tmp/*' \
--exclude='var/log' --exclude='var/log/*' \
--exclude='var/lib/dnf' --exclude='var/lib/dnf/*' \
--exclude='var/lib/containers/storage/overlay' \
--exclude='var/lib/containers/storage/overlay/*' \
home root etc var cosmos-storage mnt opt srv usr/local"

# Compress on the host, not on the phone: the old ARM64 device stays
# responsive and only has to stream the tar archive over SSH.
if [[ -n "${SSH_PASS:-}" ]]; then
    command -v sshpass >/dev/null 2>&1 || {
        echo "ERROR: sshpass is required when SSH_PASS is set" >&2
        exit 1
    }
    export SSHPASS="$SSH_PASS"
    REMOTE_CMD="sudo -S -p '' ionice -c 2 -n 7 ${REMOTE_TAR}"
    echo "Backing up ${TARGET} over SSH (password auth, host compression) -> ${OUT}" >&2
    printf '%s\n' "$SSH_PASS" | sshpass -e ssh "${SSH_OPTS[@]}" -p "$SSH_PORT" \
        "$TARGET" "$REMOTE_CMD" | zstd -T0 -3 -c > "$PARTIAL"
else
    REMOTE_CMD="sudo -n ionice -c 2 -n 7 ${REMOTE_TAR}"
    echo "Backing up ${TARGET} over SSH (key auth, host compression) -> ${OUT}" >&2
    ssh "${SSH_OPTS[@]}" -p "$SSH_PORT" "$TARGET" "$REMOTE_CMD" | \
        zstd -T0 -3 -c > "$PARTIAL"
fi

echo "Verifying archive..." >&2
zstd -t "$PARTIAL" >/dev/null
mv "$PARTIAL" "$OUT"
(
    cd "$(dirname "$OUT")"
    sha256sum "$(basename "$OUT")" > "$(basename "$OUT").sha256"
)
SIZE="$(stat -c '%s' "$OUT")"
cat > "${OUT}.info" <<EOF
source_host=${TARGET}
created_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)
archive_bytes=${SIZE}
sha256=$(awk '{print $1}' "${OUT}.sha256")
EOF
echo "Backup complete: ${OUT} (${SIZE} bytes)" >&2
cat "${OUT}.sha256"
