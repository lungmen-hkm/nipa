#!/bin/sh
# Nipa boot health check: confirm sshd + network are healthy, then reset the
# file-level Virtual A/B boot counter so the next reboot uses the active slot.
STATE="${NIPA_STORE_DIR:-/var/lib/nipa/store}/boot.state"

healthy() {
    systemctl is-active --quiet sshd 2>/dev/null || return 1
    if command -v ip >/dev/null 2>&1; then
        if ip route show default 2>/dev/null | grep -q .; then
            return 0
        fi
        if ip -o link show 2>/dev/null | awk '$2 != "lo:"' | grep -q 'state UP'; then
            return 0
        fi
    fi
    return 1
}

ok=0
for i in $(seq 1 30); do
    if healthy; then
        ok=1
        break
    fi
    sleep 2
done

if [ "$ok" -ne 1 ]; then
    logger -t nipa-watchdog "sshd/network not healthy; leaving boot counter incremented" 2>/dev/null || true
    exit 1
fi

if [ -f "$STATE" ]; then
    tmp="${STATE}.tmp"
    if sed 's/^boot_attempts=.*/boot_attempts=0/' "$STATE" > "$tmp" && mv -f "$tmp" "$STATE"; then
        sync
        logger -t nipa-watchdog "boot healthy; confirmed active slot" 2>/dev/null || true
    else
        rm -f "$tmp"
        logger -t nipa-watchdog "boot healthy but failed to update boot.state" 2>/dev/null || true
        exit 1
    fi
else
    logger -t nipa-watchdog "boot healthy (no A/B boot.state present)" 2>/dev/null || true
fi
exit 0
