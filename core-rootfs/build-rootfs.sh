#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_DIR="$REPO_ROOT/out"
IMAGE_NAME="nipa-rootfs:dev"
CONTAINER_NAME="nipa-rootfs-export"
OUT_TAR="$OUT_DIR/nipa-rootfs-aarch64-dev.tar.gz"

mkdir -p "$OUT_DIR"

echo "[nipa] Building aarch64 rootfs image..."
podman build \
  --platform linux/arm64 \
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