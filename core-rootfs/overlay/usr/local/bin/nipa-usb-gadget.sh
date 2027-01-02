#!/bin/sh
# Nipa USB gadget networking (ECM/NCM/RNDIS) with zero-config mesh identity.
# Stable identity comes from SoC serial or a persistent /data ID; a random
# boot_id is only the last-resort fallback.
set -e

[ -r /etc/nipa/usb.conf ] && . /etc/nipa/usb.conf 2>/dev/null || true
USB_FUNCTION="${USB_FUNCTION:-ecm}"
USB_IPV4_MODE="${USB_IPV4_MODE:-unique}"
case "$USB_FUNCTION" in
    ecm|ncm|rndis) ;;
    *) echo "[nipa-usb] unsupported USB_FUNCTION=$USB_FUNCTION, falling back to ecm" >&2; USB_FUNCTION=ecm ;;
esac

# Stable machine identity: SoC serial -> persistent /data id -> machine-id
SERIAL=""
if [ -r /sys/devices/soc0/serial_number ]; then
    SERIAL="$(cat /sys/devices/soc0/serial_number 2>/dev/null | tr -d '\r\n')"
fi
if [ -z "$SERIAL" ] && [ -r /data/.nipa-id ]; then
    SERIAL="$(cat /data/.nipa-id 2>/dev/null | tr -d '\r\n')"
fi
if [ -z "$SERIAL" ] && [ -r /etc/machine-id ]; then
    SERIAL="$(cat /etc/machine-id 2>/dev/null | tr -d '\r\n' | cut -c1-12)"
fi
if [ -z "$SERIAL" ]; then
    SERIAL="$(cat /proc/sys/kernel/random/uuid 2>/dev/null | cut -c1-12)"
    if [ -n "$SERIAL" ]; then
        mkdir -p /data 2>/dev/null || true
        echo "$SERIAL" > /data/.nipa-id 2>/dev/null || true
    fi
fi
SERIAL="${SERIAL:-nipa-000000}"

SHORT_ID="$(printf '%s' "$SERIAL" | sha256sum 2>/dev/null | cut -c1-8)"
[ -n "$SHORT_ID" ] || SHORT_ID="$(printf '%s' "$SERIAL" | cut -c1-8)"
[ -n "$SHORT_ID" ] || SHORT_ID="00000000"

# Unique hostname: <hostname_prefix>-<short-id>, or nipa-<short-id>.
NEW_HOSTNAME=""
if [ -r /etc/nipa/hostname_prefix ]; then
    PREFIX="$(cat /etc/nipa/hostname_prefix 2>/dev/null | tr -d '\r\n')"
    [ -n "$PREFIX" ] && NEW_HOSTNAME="${PREFIX}-${SHORT_ID}"
fi
if [ -z "$NEW_HOSTNAME" ]; then
    HOSTNAME_CUR="$(cat /etc/hostname 2>/dev/null | tr -d '\r\n')"
    if [ -z "$HOSTNAME_CUR" ] || [ "$HOSTNAME_CUR" = "nipa" ] || [ "$HOSTNAME_CUR" = "localhost" ]; then
        NEW_HOSTNAME="nipa-${SHORT_ID}"
    else
        NEW_HOSTNAME="$HOSTNAME_CUR"
    fi
fi
echo "$NEW_HOSTNAME" > /etc/hostname 2>/dev/null || true
echo "$NEW_HOSTNAME" > /proc/sys/kernel/hostname 2>/dev/null || true

# Deterministic locally administered MAC pair (02:xx:xx:xx:xx:xx)
mac_from_hash() {
    h="$(printf '%s' "$1" | sha256sum 2>/dev/null | cut -c1-10)"
    [ -n "$h" ] || h="0000000000"
    printf '02:%s:%s:%s:%s:%s' \
        "$(printf '%s' "$h" | cut -c1-2)" \
        "$(printf '%s' "$h" | cut -c3-4)" \
        "$(printf '%s' "$h" | cut -c5-6)" \
        "$(printf '%s' "$h" | cut -c7-8)" \
        "$(printf '%s' "$h" | cut -c9-10)"
}
DEV_ADDR="$(mac_from_hash "${SERIAL}-dev")"
HOST_ADDR="$(mac_from_hash "${SERIAL}-host")"

G="/sys/kernel/config/usb_gadget/nipa"
if ! mountpoint -q /sys/kernel/config 2>/dev/null; then
    mount -t configfs none /sys/kernel/config 2>/dev/null || true
fi

# If a previous run left a bound gadget with usb0, only re-apply addressing.
BOUND=0
if [ -d "$G" ]; then
    if [ -n "$(cat "$G/UDC" 2>/dev/null)" ]; then
        if [ -d /sys/class/net/usb0 ]; then
            BOUND=1
        else
            echo "" > "$G/UDC" 2>/dev/null || true
            sleep 0.2
        fi
    fi
fi

cd "$G" 2>/dev/null || {
    mkdir -p "$G"
    cd "$G"
}
if [ "$BOUND" -ne 1 ]; then
    echo 0x1d6b > idVendor   # Linux Foundation
    echo 0x0104 > idProduct  # Multifunction Composite Gadget
    echo 0x0100 > bcdDevice
    echo 0x0200 > bcdUSB
    mkdir -p strings/0x409
    echo "nipa-${SERIAL}"      > strings/0x409/serialnumber
    echo "Nipa Project"        > strings/0x409/manufacturer
    echo "Nipa Mini Server"    > strings/0x409/product
    mkdir -p configs/c.1/strings/0x409
    echo "USB Ethernet" > configs/c.1/strings/0x409/configuration
    echo 250 > configs/c.1/MaxPower

    FUNC="functions/${USB_FUNCTION}.usb0"
    mkdir -p "$FUNC"
    [ -w "$FUNC/dev_addr" ]  && echo "$DEV_ADDR"  > "$FUNC/dev_addr"  || true
    [ -w "$FUNC/host_addr" ] && echo "$HOST_ADDR" > "$FUNC/host_addr" || true
    ln -sf "$FUNC" configs/c.1/

    UDC_NAME=$(ls /sys/class/udc 2>/dev/null | head -n1)
    if [ -z "$UDC_NAME" ]; then
        echo "[nipa-usb] WARNING: No UDC found in /sys/class/udc" >&2
        exit 1
    fi
    echo "$UDC_NAME" > UDC
fi

# Wait for the ECM/NCM netdevice to appear, then assign the unique address
i=0
while [ ! -d /sys/class/net/usb0 ] && [ $i -lt 40 ]; do
    sleep 0.25
    i=$((i + 1))
done
if [ ! -d /sys/class/net/usb0 ]; then
    echo "[nipa-usb] WARNING: usb0 interface did not appear" >&2
    exit 1
fi
ip link set usb0 up
if [ "$USB_IPV4_MODE" = "legacy" ]; then
    ip addr replace 10.15.19.1/24 dev usb0
else
    HEX4="$(printf '%s' "$SERIAL" | sha256sum 2>/dev/null | cut -c1-4)"
    if [ -n "$HEX4" ]; then
        VAL=$((0x$HEX4))
        OCT1=$((16 + (VAL % 16)))
        OCT2=$((2 + ((VAL / 16) % 252)))
    else
        OCT1=16
        OCT2=16
    fi
    ip addr replace "172.${OCT1}.${OCT2}.1/30" dev usb0
fi
echo "[nipa-usb] hostname=${NEW_HOSTNAME} function=${USB_FUNCTION} mac=${DEV_ADDR} ipv4=$(ip -4 -o addr show usb0 2>/dev/null | awk '{print $4}')"
