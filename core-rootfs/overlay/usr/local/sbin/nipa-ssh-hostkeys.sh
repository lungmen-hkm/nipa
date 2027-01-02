#!/bin/sh
# Keep SSH host keys stable across immutable-rootfs reboots by storing them
# under the persistent /data tree.
set -eu

PERSIST=/data/etc/ssh
mkdir -p /etc/ssh "$PERSIST"
chmod 700 "$PERSIST"

# Restore any previously persisted keys into the boot overlay.
for f in "$PERSIST"/ssh_host_*; do
    [ -f "$f" ] || continue
    base="${f##*/}"
    cp -f "$f" "/etc/ssh/$base"
    case "$base" in
        *.pub) chmod 0644 "/etc/ssh/$base" ;;
        *)     chmod 0600 "/etc/ssh/$base" ;;
    esac
done

# Generate a full key set if the image/overlay has none yet.
if ! ls /etc/ssh/ssh_host_*_key >/dev/null 2>&1; then
    ssh-keygen -A
fi

# Persist the active keys for the next boot.
for f in /etc/ssh/ssh_host_*; do
    [ -f "$f" ] || continue
    base="${f##*/}"
    cp -f "$f" "$PERSIST/$base"
    case "$base" in
        *.pub) chmod 0644 "$PERSIST/$base" ;;
        *)     chmod 0600 "$PERSIST/$base" ;;
    esac
done
