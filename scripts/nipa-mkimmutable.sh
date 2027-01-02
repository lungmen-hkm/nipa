#!/usr/bin/env bash
# Build immutable rootfs image + file-level Virtual A/B store image.
# Usage: nipa-mkimmutable.sh <stage_dir> <work_dir> <squashfs|erofs> <store_size>
set -euo pipefail

STAGE_DIR="${1:?stage dir required}"
WORK_DIR="${2:?work dir required}"
FORMAT="${3:-squashfs}"
STORE_SIZE="${4:-4G}"

log()  { printf '\033[1;32m[nipa-immutable]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[nipa-immutable]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[nipa-immutable]\033[0m %s\n' "$*" >&2; exit 1; }

userns_run() {
    if [[ "${EUID}" -eq 0 ]]; then
        "$@"
    else
        podman unshare "$@"
    fi
}

mkdir -p "$WORK_DIR"
STORE_STAGE="$(mktemp -d "${WORK_DIR}/.store-stage.XXXXXX")"
cleanup() { userns_run rm -rf "$STORE_STAGE" 2>/dev/null || true; }
trap cleanup EXIT

ROOTFS_IMG="${WORK_DIR}/nipa-rootfs.${FORMAT}"
case "$FORMAT" in
    squashfs|erofs) ;;
    *) die "unsupported immutable rootfs format: $FORMAT (use squashfs or erofs)" ;;
esac
rm -f "$ROOTFS_IMG"

case "$FORMAT" in
    squashfs)
        command -v mksquashfs >/dev/null 2>&1 || \
            die "mksquashfs not found (install squashfs-tools on the build host)"
        log "Creating immutable squashfs (zstd) rootfs: $ROOTFS_IMG"
        userns_run mksquashfs "$STAGE_DIR" "$ROOTFS_IMG" \
            -comp zstd -noappend -no-progress >/dev/null
        ;;
    erofs)
        command -v mkfs.erofs >/dev/null 2>&1 || \
            die "mkfs.erofs not found (install erofs-utils on the build host)"
        log "Creating immutable erofs (lz4) rootfs: $ROOTFS_IMG"
        userns_run mkfs.erofs -zlz4 "$ROOTFS_IMG" "$STAGE_DIR" >/dev/null
        ;;
esac

# Populate the userdata store:
#   nipa_a.<fmt>, nipa_b.<fmt>, boot.state, data/
log "Preparing file-level Virtual A/B store staging..."
cp -f "$ROOTFS_IMG" "${STORE_STAGE}/nipa_a.${FORMAT}"
cp -f "$ROOTFS_IMG" "${STORE_STAGE}/nipa_b.${FORMAT}"
cat > "${STORE_STAGE}/boot.state" <<'EOF'
active_slot=a
fallback_slot=b
boot_attempts=0
max_attempts=3
EOF
mkdir -p "${STORE_STAGE}/data"
if [[ -n "${NIPA_STORE_DATA_ARCHIVE:-}" ]]; then
    [[ -f "${NIPA_STORE_DATA_ARCHIVE}" ]] || \
        die "data archive not found: ${NIPA_STORE_DATA_ARCHIVE}"
    log "Importing legacy data archive into store data/legacy-root/..."
    mkdir -p "${STORE_STAGE}/data/legacy-root"
    case "${NIPA_STORE_DATA_ARCHIVE}" in
        *.zst)
            command -v zstd >/dev/null 2>&1 || die "zstd not found for .zst archive"
            zstd -dc "${NIPA_STORE_DATA_ARCHIVE}" | \
                userns_run tar --numeric-owner -xpf - \
                -C "${STORE_STAGE}/data/legacy-root"
            ;;
        *.gz|*.tgz)
            gzip -dc "${NIPA_STORE_DATA_ARCHIVE}" | \
                userns_run tar --numeric-owner -xpf - \
                -C "${STORE_STAGE}/data/legacy-root"
            ;;
        *)
            userns_run tar --numeric-owner -xpf "${NIPA_STORE_DATA_ARCHIVE}" \
                -C "${STORE_STAGE}/data/legacy-root"
            ;;
    esac
fi

STORE_IMG="${WORK_DIR}/nipa-data.img"
rm -f "$STORE_IMG"
log "Creating ext4 store image (${STORE_SIZE}, label=nipa-data): $STORE_IMG"
truncate -s "$STORE_SIZE" "$STORE_IMG"
if ! userns_run mkfs.ext4 -F -L nipa-data -d "$STORE_STAGE" "$STORE_IMG" >/dev/null; then
    rm -f "$STORE_IMG"
    die "mkfs.ext4 failed (is STORE_SIZE large enough for both slot images?)"
fi
log "Immutable A/B artifacts ready:"
log "  rootfs image: $ROOTFS_IMG ($(du -h "$ROOTFS_IMG" | cut -f1))"
log "  store image:  $STORE_IMG ($(du -h "$STORE_IMG" | cut -f1), sparse $(stat -c '%s' "$STORE_IMG") bytes)"
