# Flashing the immutable Nipa image on Xiaomi Redmi Note 5 Pro (whyred)

This guide migrates a working `xiaomi/whyred` device from the legacy
direct-ext4 rootfs (`LABEL=nipa-root`) to the immutable squashfs rootfs with
a 128 MiB zram overlay, a compressed zram swap device, file-level Virtual A/B
slots, and a persistent `nipa-data` store on `userdata`.

**Flashing `userdata` erases the old root filesystem.** Do not flash anything
until the legacy data backup in step 2 has completed and its checksum has been
verified.

## 1. Prerequisites

On the host:

```sh
sudo dnf install android-tools fastboot squashfs-tools zstd sshpass
# mkbootimg is required to rebuild boot.img; img2simg for sparse images.
```

On the device:

- Bootloader unlocked; `fastboot devices` must show the expected serial
  (for the reference unit, `499b75c0`). Confirm this before any flash.
- Battery above 50 %, stable USB data cable, and no other fastboot devices
  connected.
- A way to reach the legacy rootfs over SSH while it is still booted, either
  over USB networking (`nipa@10.15.19.1`) or Wi-Fi (`nipa@192.168.XX.XX`).

## 2. Back up the legacy Linux data

The backup helper streams a compressed archive of the persistent legacy trees
from the running phone to the host. It excludes the old OS (`/usr`), caches,
logs, temporary files, and the large re-downloadable container image layer
cache (`/var/lib/containers/storage/overlay`). It includes:

`/home`, `/root`, `/etc`, `/var` (including container volumes and metadata),
`/cosmos-storage`, `/mnt`, `/opt`, `/srv`, and `/usr/local`.

If you deliberately skip the backup, flashing `userdata` destroys the legacy
data; the new image will boot with a fresh persistent home under
`/data/home/nipa` instead.

```sh
cd /home/lungmenhkm/Project/nipa
mkdir -p work/backups

# USB gadget networking is faster than Wi-Fi. Use nipa@192.168.1.26 if needed.
SSH_PASS='<legacy nipa password>' \
  scripts/nipa-whyred-backup.sh \
  nipa@10.15.19.1 \
  work/backups/whyred-legacy-data-$(date +%Y%m%d).tar.zst

cat work/backups/whyred-legacy-data-*.tar.zst.sha256
cat work/backups/whyred-legacy-data-*.tar.zst.info
```

Verify the archive is not truncated before continuing:

```sh
zstd -t work/backups/whyred-legacy-data-$(date +%Y%m%d).tar.zst
sha256sum -c work/backups/whyred-legacy-data-$(date +%Y%m%d).tar.zst.sha256
```

Save the current `boot` partition too, so the legacy boot image can be restored
if an emergency rollback is needed. Run on the phone (use the actual block
device discovered from `ls -l /dev/disk/by-partlabel/boot` on that system):

```sh
ssh nipa@10.15.19.1 \
  "sudo dd if=/dev/disk/by-partlabel/boot of=/tmp/boot-legacy.img bs=1M"
scp nipa@10.15.19.1:/tmp/boot-legacy.img work/backups/boot-legacy.img
sha256sum work/backups/boot-legacy.img
```

## 3. Build the new image with the data archive embedded

Create a provisioning config outside version control and set the Wi-Fi
credentials and optional SSH keys there. Do not commit credentials to the
repository.

```sh
cp nipa.conf.example my-whyred.conf
# edit my-whyred.conf: device, wifi_ssid, wifi_psk, ssh_authorized_keys, ...
```

Build the immutable rootfs, the `nipa-data` store and `boot.img`. Pass the
verified backup archive with `--data-archive` to migrate old data; it is
unpacked into `data/legacy-root/` inside the store image by
`scripts/nipa-mkimmutable.sh`. Omit `--data-archive` for a clean fresh install
(the bootstrap store grows to the full 51.4 GiB partition on first boot and
`/home/nipa` is created persistently on first boot).

```sh
./nipa-build xiaomi/whyred \
  --config my-whyred.conf \
  --data-archive work/backups/whyred-legacy-data-$(date +%Y%m%d).tar.zst

# Or, fresh install without migrating legacy data:
# ./nipa-build xiaomi/whyred --config my-whyred.conf
```

Artifacts:

- `work/xiaomi/whyred/nipa-rootfs.squashfs` — read-only squashfs rootfs
- `work/xiaomi/whyred/nipa-data.img` — ext4 store (`LABEL=nipa-data`) with
  `nipa_a.squashfs`, `nipa_b.squashfs`, `boot.state`, `data/legacy-root/`
- `work/xiaomi/whyred/boot.img` — mainline kernel + Nipa initramfs
- `out/whyred/initramfs.cpio.gz`

Convert the store image to fastboot-friendly sparse format and record its hash:

```sh
scripts/nipa-whyred-make-sparse.sh work/xiaomi/whyred/nipa-data.img
# -> work/xiaomi/whyred/nipa-data.sparse.img (+ .sha256)
sha256sum -c work/xiaomi/whyred/nipa-data.sparse.img.sha256
```

For whyred, `NIPA_STORE_SIZE` in `device.conf` is set to `3G`. The sparse
image contains only allocated blocks of this 3 GiB bootstrap store (usually
~300 MiB on disk); this stays safely below whyred's fastboot sparse-writer
limit, which silently drops chunks past 4 GiB of expanded offsets. On first
boot `nipa-grow-store.service` expands the mounted ext4 filesystem online to
the full ~51.4 GiB `userdata` partition.

To assemble the complete flashable bundle (boot image, sparse store image,
checksums and this tutorial) under `out/whyred/flashable/`:

```sh
scripts/nipa-whyred-release.sh
# out/whyred/flashable/{dummy.img,boot.img,nipa-data.sparse.img,SHA256SUMS,README.md,FLASH.txt}
```

## 4. Persistent data and legacy migration on first boot

Writable data is kept on the persistent store, never in the zram overlay:

- With `--data-archive`, the initramfs reads `/data/legacy-root/` and:
  - copies legacy `/etc/machine-id` into the new root (stable device identity
    and USB MAC derivation),
  - copies legacy SSH host keys (`/etc/ssh/ssh_host_*`) so existing clients
    keep the same host key,
  - bind-mounts the preserved legacy trees at their familiar paths:
    - `/data/legacy-root/home/nipa` → `/home/nipa`
    - `/data/legacy-root/var/lib/containers` → `/var/lib/containers`
    - `/data/legacy-root/cosmos-storage` → `/cosmos-storage` (when present).
- Without an archive (fresh install), the initramfs creates
  `/data/home/nipa` on first boot, seeds it from the image's default user home
  files, and bind-mounts it at `/home/nipa`. Rootful container storage is
  bound from `/data/var/lib/containers`.
- `nipa-ssh-hostkeys.service` persists generated SSH host keys in
  `/data/etc/ssh/` so the host key remains stable across immutable reboots.

All other migrated legacy files remain intact at `/data/legacy-root/` for
manual recovery. Wi-Fi is provided by the profile injected from
`my-whyred.conf` (or the run's temporary config), not by blindly reusing the
old `/etc/NetworkManager` directory. The old password hashes remain in
`/data/legacy-root/etc/shadow` when archived; the new image's default login is
`nipa` / `nipa` unless the build config disables password authentication or
injects keys. Change the password after the first login.

## 5. Flash with fastboot

1. Reboot the phone into bootloader/fastboot mode (for example
   `ssh -t nipa@10.15.19.1 'sudo reboot bootloader'` and enter the `nipa`
   password at the prompt, or hold the device's fastboot key combination).
   Wait for the fastboot device to enumerate.
2. Verify the device and target partitions:

```sh
fastboot devices
# Expected serial: 499b75c0
fastboot getvar product
fastboot getvar partition-size:userdata
fastboot getvar partition-size:boot
```

3. Bypass whyred's anti-rollback gate for this fastboot session. Without
   this, the bootloader can reject writes with `Anti-rollback check failed`.
   The bypass must be repeated after every reboot into fastboot:

```sh
dd if=/dev/zero of=work/backups/dummy.img bs=8K count=1
fastboot flash antirbpass work/backups/dummy.img
```

4. Flash `boot` and the sparse `userdata` store, then reboot:

```sh
fastboot flash boot work/xiaomi/whyred/boot.img
fastboot flash userdata work/xiaomi/whyred/nipa-data.sparse.img
fastboot reboot
```

If the host `fastboot` is old or the sparse transfer stalls, retry the
`userdata` flash with chunking enabled, e.g. `fastboot -S 256M flash userdata
work/xiaomi/whyred/nipa-data.sparse.img`.

Only flash `boot` and `userdata` for this procedure. Do not flash
`preloader`, `abl`, `modem`, `vbmeta` or other vendor partitions.

Optional pre-flash smoke test: with the legacy `userdata` still intact,
`fastboot boot work/xiaomi/whyred/boot.img` boots the new kernel/initramfs in
RAM; its legacy `LABEL=nipa-root` fallback should bring up the old rootfs.
This does not write `userdata`, but it does run the new initramfs against the
legacy rootfs, so only do it after the backup is complete. A normal reboot
returns to the previous system.

## 6. First-boot verification

Wait for the device to boot (first boot can take a minute while zram and
services initialize), then connect over SSH. If the device does not appear on
Wi-Fi, try the USB gadget interface; if the rootfs cannot be mounted, the
initramfs starts a debug USB ACM shell on `/dev/ttyGS0`.

```sh
ssh nipa@10.15.19.1 or use wireless ssh with local ip from your network.
# Default fresh-image password: nipa (unless keys/password-auth config changed)
```

On the phone verify the immutable layout, identity, slots, network and data:

```sh
nipa -a
findmnt -no FSTYPE,SOURCE,OPTIONS /
ls -l /etc/os-release
stat -c '%U:%G %a %N' /etc/os-release /usr/lib/os-release \
  /etc/nipa/version /etc/nipa/maintainer /etc/hostname
cat /etc/nipa/maintainer
cat /var/lib/nipa/store/boot.state
sudo nipa slot status
lsblk -f
nmcli device status
nmcli connection show --active
ip -br addr
systemctl --failed
ls -la /data /data/legacy-root /home/nipa /var/lib/containers
swapon --show
zramctl
systemctl status nipa-grow-store.service --no-pager
```

Checks that should pass:

- `/` is `overlay` with a squashfs lower (squashfs image in the store) and a
  zram upper.
- `/etc/os-release` is a symlink to `/usr/lib/os-release`; release metadata is
  root-owned and `0644`.
- `/etc/nipa/maintainer` contains the device maintainer from `device.conf`.
- `boot.state` initially shows `active_slot=a`, `fallback_slot=b`; after the
  watchdog confirms `sshd` and networking, `boot_attempts` resets to `0`.
- Wi-Fi is connected with the configured profile and SSH is reachable.
- Swap is active on `/dev/zram1` (compressed RAM swap) while `zram0` remains
  the 128 MiB rootfs overlay upper.
- `nipa-grow-store.service` grew the 3 GiB bootstrap filesystem to fill the
  `userdata` partition, so `df -h /data` reports ~50 GiB usable.
- `/data/legacy-root` and the bind-mounted home/container trees contain the
  legacy data (or fresh-install defaults when no archive was used).

Verify persistence across a reboot:

```sh
touch /home/nipa/.nipa-persist-test
sudo touch /data/.nipa-persist-test
sync
sudo reboot
# after reconnect:
ls -l /home/nipa/.nipa-persist-test /data/.nipa-persist-test
rm /home/nipa/.nipa-persist-test
sudo rm /data/.nipa-persist-test
```

## 7. Storage layout — getting the full 51 GiB

The new image does not split `userdata` into a small rootfs plus a small data
partition. The flashable store is a 3 GiB bootstrap ext4 image labeled
`nipa-data` (small enough for whyred fastboot to write all chunks reliably),
and on first boot `nipa-grow-store.service` runs `resize2fs` online so the
filesystem spans the whole `userdata` partition (51.37 GiB on the 64 GB
whyred). The resized store contains:

- `nipa_a.squashfs` and `nipa_b.squashfs` — two read-only rootfs slots
  (~152 MiB each).
- `boot.state` — Virtual A/B boot counter.
- `data/` — the persistent data tree, including `data/legacy-root/` with the
  migrated legacy files.

The initramfs bind-mounts `data/` on `/data`. On a fresh install,
`/home/nipa` is bind-mounted from `/data/home/nipa` and
`/var/lib/containers` from `/data/var/lib/containers`; when a legacy archive
is present they come from `/data/legacy-root/...` instead. Therefore the entire
store capacity is available to writable data; runtime writes to the immutable
rootfs go to the 128 MiB zram overlay and do not consume eMMC space.

Verify capacity and usage on the phone:

```sh
df -h /data /home/nipa
lsblk -o NAME,SIZE,FSTYPE,LABEL,MOUNTPOINTS
sudo dumpe2fs -h /dev/mmcblk1p64 | grep -E 'Filesystem label|Block count|Block size|Free blocks'
sudo nipa slot status
```

The bootstrap size comes from `NIPA_STORE_SIZE="3G"` in
`devices/xiaomi/whyred/device.conf`; keep it below 4 GiB for whyred fastboot.
The first-boot auto-grow is idempotent. To verify or re-run it manually:

```sh
systemctl status nipa-grow-store.service --no-pager
sudo /usr/local/sbin/nipa-grow-store.sh
sudo blockdev --getsize64 /dev/mmcblk1p64   # partition bytes
df -B1 /data                                 # filesystem bytes
df -h /data
```

`df -h /data` should report roughly 51 GiB total (~50 GiB after ext4
metadata) with the two rootfs slots and persistent data using only a few
hundred MiB. Use `/home/nipa` for normal user files and `/data` (root-owned)
from services or with `sudo`; files written elsewhere under `/` are discarded
on reboot.

## 8. Rollback and recovery

### Rootfs slot rollback

`nipa-data` stores two sibling rootfs slots and `boot.state`. The initramfs
swaps to the fallback slot automatically after `max_attempts` (default 3)
unhealthy boots, where health means `sshd` plus working networking.

Manual slot operations:

```sh
sudo nipa slot status
sudo nipa slot rollback          # swap active/fallback, attempts = 0
sudo nipa slot set b             # or select b explicitly if staged healthy
sudo nipa slot update /path/to/new.squashfs  # stage other slot and activate
sudo reboot
```

Because the initial build has identical `nipa_a`/`nipa_b` images, the first
rollback is a no-op image-wise until a newer rootfs is staged with
`nipa slot update`.

### Boot image or userdata recovery via fastboot

If the kernel/initramfs does not reach the initramfs debug shell:

```sh
fastboot devices
# Bypass whyred anti-rollback for this fastboot session first:
dd if=/dev/zero of=work/backups/dummy.img bs=8K count=1
fastboot flash antirbpass work/backups/dummy.img
fastboot flash boot work/backups/boot-legacy.img   # saved old boot image
# Optional legacy rootfs restore, if available:
# scripts/nipa-whyred-make-sparse.sh work/xiaomi/whyred/nipa-rootfs-55g.img
# fastboot flash userdata work/xiaomi/whyred/nipa-rootfs-55g.sparse.img
fastboot reboot
```

If only the new store needs reflashing, rebuild `nipa-data.img` with the
verified backup archive (step 3), convert it to sparse, and flash `userdata`
again.

### Restoring data from the host backup

The host archive is independent of the phone and is the last-resort copy. To
inspect or extract it without touching a live system:

```sh
zstd -dc work/backups/whyred-legacy-data-YYYYMMDD.tar.zst \
  | tar --numeric-owner -xpf - -C /tmp/whyred-restore
```

To restore onto a running Nipa system, extract to a staging directory under
`/data` (or copy individual paths back), then copy to the desired location:

```sh
sudo mkdir -p /data/restore
zstd -dc work/backups/whyred-legacy-data-YYYYMMDD.tar.zst \
  | sudo tar --numeric-owner -xpf - -C /data/restore
```

If restoring into a fresh legacy ext4 rootfs rescue environment, extract with
`-C /` only after confirming the target root is the rescue environment, not the
host.
