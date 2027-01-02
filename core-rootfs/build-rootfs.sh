#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_DIR="$REPO_ROOT/out"
IMAGE_NAME="nipa-rootfs:dev"
CONTAINER_NAME="nipa-rootfs-export"
OUT_TAR="$OUT_DIR/nipa-rootfs-aarch64-dev.tar.gz"

# Load release metadata (single source of truth).
BUILD_ID_OVERRIDE="${BUILD_ID:-}"
# shellcheck source=/dev/null
source "$REPO_ROOT/release.env"
BUILD_ID="${BUILD_ID_OVERRIDE:-${BUILD_ID:-}}"
if [[ -z "$BUILD_ID" ]]; then
    BUILD_ID="$(git -C "$REPO_ROOT" describe --tags --always --dirty 2>/dev/null || true)"
    if [[ -z "$BUILD_ID" ]]; then
        BUILD_ID="$(date -u +%Y%m%d)"
    fi
fi
if [[ -n "${NIPA_HOSTNAME:-}" ]]; then
    HOSTNAME="$NIPA_HOSTNAME"
fi

mkdir -p "$OUT_DIR"

echo "[nipa] Building aarch64 rootfs image..."
podman build \
  --platform linux/arm64 \
  --build-arg "NAME=${NAME}" \
  --build-arg "ID=${ID}" \
  --build-arg "ID_LIKE=${ID_LIKE:-}" \
  --build-arg "RELEASE_VER=${RELEASE_VER}" \
  --build-arg "CODENAME=${CODENAME}" \
  --build-arg "BUILD_ID=${BUILD_ID}" \
  --build-arg "HOME_URL=${HOME_URL:-}" \
  --build-arg "ANSI_COLOR=${ANSI_COLOR:-}" \
  --build-arg "HOSTNAME=${HOSTNAME}" \
  -t "$IMAGE_NAME" \
  -f "$SCRIPT_DIR/Containerfile" \
  "$SCRIPT_DIR"

echo "[nipa] Creating temporary container for export..."
podman rm -f "$CONTAINER_NAME" >/dev/null 2>&1 || true
podman create --name "$CONTAINER_NAME" --platform linux/arm64 "$IMAGE_NAME" /sbin/init >/dev/null

echo "[nipa] Exporting rootfs to $OUT_TAR..."
podman export "$CONTAINER_NAME" | gzip -9 > "$OUT_TAR"

echo "[nipa] Cleaning up temporary container..."
podman rm -f "$CONTAINER_NAME" >/dev/null

echo "[nipa] Done! -> $OUT_TAR ($(du -h "$OUT_TAR" | cut -f1))"
