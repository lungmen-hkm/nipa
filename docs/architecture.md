# Nipa Architecture — Immutable Headless ARM64 Appliance

This document describes the implemented architecture for Nipa (Native Image for
Portable ARM64). It turns a repurposed Android device into a minimal, headless,
self-healing mainline Linux server appliance.

## 1. Design goals

- **Mainline-first:** CPU, PMIC/charging, Wi-Fi, USB-OTG and USB networking on
  mainline kernels.
- **Zero-bloat surface:** no UI, camera, audio, binder, or vendor cloud stack.
- **Crash-safe storage:** immutable read-only rootfs + compressed zram overlay
  and zram swap.
- **Recoverable updates:** file-level Virtual A/B slots inside the userdata
  store, with health-check based auto-rollback.
- **Zero-touch provisioning:** one declarative `nipa.conf` drives Wi-Fi, SSH
  keys, hostname, USB gadget mode and power limits during build.
- **Fleet friendly:** unique hostname/MAC/subnet per device, IPv6 link-local +
  mDNS discovery, and a custom `nipa` CLI.

## 2. Immutable rootfs + zram overlay

### Kernel requirements

`devices/xiaomi/whyred/kernel/config-nipa-qcom-sdm660.aarch64` enables:

```
CONFIG_SQUASHFS=y
CONFIG_SQUASHFS_ZSTD=y
CONFIG_EROFS_FS=y
CONFIG_EROFS_FS_ZIP=y
CONFIG_OVERLAY_FS=y
CONFIG_ZRAM=y
CONFIG_ZSMALLOC=y
CONFIG_SWAP=y
CONFIG_CRYPTO_LZ4=y
CONFIG_CRYPTO_ZSTD=y
```

Squashfs (zstd) is built-in and is the default rootfs image format; EROFS
(LZ4/zstd) is also supported by the builder and initramfs.

### Boot flow

The Nipa initramfs (`devices/xiaomi/whyred/initramfs/init`) implements:

1. Finds a `nipa-data` store partition containing `boot.state` and
   `nipa_a.*`/`nipa_b.*` rootfs images (typically `userdata`).
2. Reads `boot.state`, applies Virtual A/B rollback selection, increments
   `boot_attempts`, and writes the state back before mounting.
3. Mounts the active rootfs image read-only via loopback as overlayfs
   `lowerdir`.
4. Creates `zram0` (128 MiB, LZ4), initializes it from the tiny preformatted
   ext4 template embedded in the initramfs, and mounts it as the overlay
   `upperdir`/`workdir`. If zram is unavailable it falls back to a 128 MiB
   tmpfs upper.
5. Mounts the overlayfs merged root; bind-mounts persistent `/data` from the
   store's `data/` directory and exposes the store read-write at
   `/var/lib/nipa/store` for slot management and health confirmation.
   When a migration archive is present, it restores legacy `/etc/machine-id`
   and SSH host keys per boot and bind-mounts legacy `home/nipa`,
   `var/lib/containers` and `cosmos-storage` from `/data/legacy-root/`.
   On a fresh install, `/home/nipa` is seeded and bound from
   `/data/home/nipa`, and rootful container storage from
   `/data/var/lib/containers`.
6. Installs/refreshes required systemd units, radio helpers and firmware
   payloads, then `switch_root`s into systemd.
7. Backward-compatible fallbacks still support direct ext4 `LABEL=nipa-root`
   and the older userdata image-file layout.

Runtime changes live only in zram; `/data` persists across reboots; the
immutable baseline always stays clean after reboot. `zram0` is dedicated to the
128 MiB overlay upper; `zram-generator` creates `zram1` as compressed swap
(half of RAM, capped at 2 GiB, LZ4) via
`/etc/systemd/zram-generator.conf`.

On whyred, the flashable `nipa-data` store is built as a 3 GiB bootstrap image
because fastboot's sparse writer drops chunks past 4 GiB of expanded offsets.
`nipa-grow-store.service` runs `nipa-grow-store.sh` on boot, which uses
`resize2fs` to grow the mounted ext4 filesystem online to the full `userdata`
partition (~51.4 GiB) while adding the corresponding inode capacity. The
operation is idempotent and leaves `/data` intact on subsequent boots.

### Builder

`nipa-build` reads device config variables:

```
NIPA_IMMUTABLE_ROOTFS="1"
NIPA_ROOTFS_FORMAT="squashfs"   # or "erofs" (requires EROFS_FS=y in the kernel)
NIPA_STORE_SIZE="3G"            # whyred bootstrap; grows to full userdata on boot
```

and calls `scripts/nipa-mkimmutable.sh`, producing:

- `work/<vendor>/<codename>/nipa-rootfs.<format>` — immutable rootfs image
- `work/<vendor>/<codename>/nipa-data.img` — ext4 (`LABEL=nipa-data`) store
  containing:
  - `nipa_a.<format>`
  - `nipa_b.<format>`
  - `boot.state` (`active_slot`, `fallback_slot`, `boot_attempts`,
    `max_attempts`)
  - `data/` persistent directory

`nipa-build xiaomi/whyred --data-archive backup.tar.zst` extracts a legacy data
archive into `data/legacy-root/` while creating the store image. See
[docs/flashing-whyred.md](flashing-whyred.md) for the complete backup,
migration, flashing, verification and rollback procedure.

Requires `squashfs-tools` (`mksquashfs`) or `erofs-utils` (`mkfs.erofs`) on the
build host.

## 3. File-level Virtual A/B + auto-rollback

### `boot.state`

```
active_slot=a
fallback_slot=b
boot_attempts=0
max_attempts=3
```

Initramfs behavior:

- If `boot_attempts >= max_attempts`, swap `active_slot` and `fallback_slot`,
  reset `boot_attempts=0`, and boot the previous healthy slot.
- Otherwise increment `boot_attempts` and boot the active slot.

### Health confirmation

`nipa-watchdog.service` runs `/usr/local/sbin/nipa-watchdog.sh` after
`network-online.target` and `sshd.service`. It checks:

- `sshd` active
- healthy networking (default route or an UP non-loopback interface)

If healthy, it resets `boot_attempts=0` in the store's `boot.state`; if not,
the counter remains incremented so the next reboot eventually rolls back.

### CLI slot management

```sh
nipa slot status
sudo nipa slot update /path/to/nipa-rootfs.squashfs
sudo nipa slot set b
sudo nipa slot rollback
```

## 4. Zero-config USB mesh identity

`/usr/local/bin/nipa-usb-gadget.sh`:

- Derives stable device identity from `/etc/machine-id`, SoC serial, or boot ID.
- Sets a unique hostname `nipa-<short-id>` unless a custom hostname was
  provisioned via `nipa.conf`.
- Generates a deterministic locally administered MAC pair for the gadget
  (`dev_addr`/`host_addr`).
- Supports ECM, NCM and RNDIS functions (`USB_FUNCTION` in
  `/etc/nipa/usb.conf`).
- Uses IPv6 link-local (automatic) + mDNS (`MulticastDNS=yes` in
  systemd-resolved) for discovery.
- Generates a unique IPv4 subnet `172.16.<hash>.1/30` to avoid collisions when
  multiple Nipa devices share a USB hub; `USB_IPV4_MODE=legacy` keeps
  `10.15.19.1/24`.

## 5. Power and battery safety

`nipa-ssh-hostkeys.service` runs `/usr/local/sbin/nipa-ssh-hostkeys.sh` before
`sshd` and keeps generated SSH host keys in `/data/etc/ssh/` across immutable
rootfs reboots.

`nipa-powerd.service` runs `/usr/local/sbin/nipa-powerd.sh`, configured by
`/etc/nipa/power.conf`:

```
BATTERY_MAX_PERCENT=60
BATTERY_MIN_PERCENT=45
BATTERY_CRITICAL_PERCENT=10
BATTERY_TEMP_MAX_C=45
BATTERY_TEMP_SHUTDOWN_C=50
CHECK_INTERVAL=10
```

It reads `/sys/class/power_supply/battery`, uses whichever mainline charge
control interface the PMIC driver exposes (`charge_behaviour`,
`charge_control_start/end_threshold`, or `charge_control_limit`), applies
hysteresis between max/min percentage, inhibits charging on over-temperature,
and performs `sync` + graceful `poweroff` at critical battery discharging or
critical temperature.

## 6. Declarative zero-touch provisioning

Example `nipa.conf`:

```yaml
device: xiaomi-whyred
hostname_prefix: nipa-node
network:
  usb_gadget: ncm
  wifi_ssid: "HomeLab_5G"
  wifi_psk: "rahasia_jaringan"
security:
  ssh_authorized_keys:
    - "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI... user@laptop"
  disable_password_auth: true
power:
  battery_max_percent: 60
  battery_min_percent: 45
```

Build with:

```sh
./nipa-build xiaomi/whyred --config nipa.conf
```

`scripts/nipa-config-inject.py` writes into the staged rootfs:

- `/etc/hostname`, `/etc/nipa/usb.conf`
- `/etc/NetworkManager/system-connections/nipa-wifi.nmconnection` and
  `/etc/wpa_supplicant/wpa_supplicant.conf`
- `/home/nipa/.ssh/authorized_keys` (+ `/root/.ssh/authorized_keys`)
- `/etc/ssh/sshd_config.d/10-nipa.conf` (`PasswordAuthentication no`)
- `/etc/nipa/power.conf` thresholds

## 7. `nipa` CLI

Installed at `/usr/local/bin/nipa` in the core rootfs. It is styled like a
custom fastfetch banner and provides:

```sh
nipa --version        # logo, version, device, maintainer, kernel, network, power
nipa -a               # alias for the full about/architecture banner
nipa -v               # alias for --version
nipa status           # banner + service states
nipa info <field>     # version|device|maintainer|hostname|ip|slot|rootfs
nipa slot ...         # Virtual A/B slot status/update/switch/rollback
nipa power            # battery capacity/status/temp + charge policy
nipa health           # run the same health check as nipa-watchdog
nipa --help
```

`nipa --version` / `nipa -a` automatically detects device model from the device
tree, reads version/maintainer metadata from `/etc/nipa/`, reports A/B slot
state, rootfs/overlay mode, zram size/algorithm, network addresses, battery
state, and service readiness.

## 8. Repository layout additions

```
core-rootfs/overlay/usr/local/bin/nipa
core-rootfs/overlay/usr/local/bin/nipa-usb-gadget.sh
core-rootfs/overlay/usr/local/sbin/nipa-watchdog.sh
core-rootfs/overlay/usr/local/sbin/nipa-powerd.sh
core-rootfs/overlay/usr/local/sbin/nipa-ssh-hostkeys.sh
core-rootfs/overlay/usr/local/sbin/nipa-grow-store.sh
core-rootfs/overlay/etc/nipa/{maintainer,power.conf,usb.conf}
core-rootfs/overlay/etc/systemd/system/{nipa-watchdog,nipa-powerd,nipa-ssh-hostkeys,nipa-grow-store}.service
core-rootfs/overlay/etc/systemd/resolved.conf.d/nipa.conf
scripts/nipa-mkimmutable.sh
scripts/nipa-config-inject.py
scripts/nipa-whyred-backup.sh
scripts/nipa-whyred-make-sparse.sh
scripts/nipa-whyred-release.sh
docs/flashing-whyred.md
nipa.conf.example
devices/xiaomi/whyred/initramfs/init
```

## 9. Known limits

- File-level rollback protects userspace/rootfs failures. Kernel panics in
  `boot.img` still require bootloader recovery/fastboot; the `recovery`
  partition can be used as a rescue slot.
- Repartitioning the eMMC GPT to absorb every Android partition is avoided for
  safety; the full userdata partition is used as the immutable store/persistent
  data area (51.4 GiB usable on a 64 GB whyred). The remaining small Android
  partitions are unused after flashing the Linux-only rootfs.
