#!/bin/sh
set -e

G="/sys/kernel/config/usb_gadget/nipa"

if ! mountpoint -q /sys/kernel/config; then
    mount -t configfs none /sys/kernel/config 2>/dev/null || true
fi

if [ -d "$G" ]; then
    exit 0
fi

SERIAL=$(cat /etc/machine-id 2>/dev/null | cut -c1-12)
if [ -z "$SERIAL" ] && [ -r /sys/devices/soc0/serial_number ]; then
    SERIAL=$(cat /sys/devices/soc0/serial_number)
fi
SERIAL="${SERIAL:-nipa-000000}"

mkdir -p "$G"
cd "$G"

echo 0x1d6b > idVendor   # Linux Foundation
echo 0x0104 > idProduct  # Multifunction Composite Gadget
echo 0x0100 > bcdDevice
echo 0x0200 > bcdUSB

mkdir -p strings/0x409
echo "nipa-${SERIAL}"   > strings/0x409/serialnumber
echo "Nipa Project"     > strings/0x409/manufacturer
echo "Nipa Mini Server" > strings/0x409/product

mkdir -p configs/c.1/strings/0x409
echo "USB Ethernet" > configs/c.1/strings/0x409/configuration
echo 250 > configs/c.1/MaxPower

mkdir -p functions/ecm.usb0
ln -sf functions/ecm.usb0 configs/c.1/

UDC_NAME=$(ls /sys/class/udc | head -n1)
if [ -n "$UDC_NAME" ]; then
    echo "$UDC_NAME" > UDC
else
    echo "[nipa-usb] WARNING: No UDC found in /sys/class/udc" >&2
    exit 1
fi

sleep 1
ip addr add 10.15.19.1/24 dev usb0 2>/dev/null || true
ip link set usb0 up