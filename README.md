# Nipa

<img src="assets/logo.png" alt="logo" width="150">

Nipa is an educational project for building a minimal, headless ARM64 server
on a repurposed mobile device. The project aims to show how a small,
self-contained Linux userspace can be assembled and run on ARM64 hardware
without a display, desktop environment, or vendor cloud services.

The goal is learning. Every component (root filesystem, kernel, boot images,
firmware, and device configuration) is laid out so that it can be inspected,
understood, and reproduced. Nothing here is intended to replace a production
server distribution, it is a hands-on exercise in embedded Linux, ARM64
boot, and headless system administration.

If you are trying to get a desktop experience using Linux on mobile devices, try [Nura](https://nura.eco) instead.

## What does Nipa stand for?

Depends on the condition (and whether it boots):
- **When it works:** **N**ative **I**mage for **P**ortable **A**RM64
- **When it breaks:** **N**ot **I**nstalled **P**roperly, **A**gain
- **When someone asks "is it stable?:** **N**ever **I**n **P**roduction, **A**migo

## Architecture & CLI
Nipa is an immutable, headless mainline appliance platform:
- Immutable read-only rootfs (squashfs zstd / erofs) with a 128 MiB LZ4 zram overlayfs upper and compressed zram swap on zram1.
- File-level Virtual A/B rootfs slots inside the userdata store, with boot-health auto-rollback.
- Zero-config USB gadget identity (unique MAC/hostname/subnet + IPv6 link-local/mDNS).
- `nipa-powerd` battery charge limiting and critical power safety.
- Declarative zero-touch provisioning from `nipa.conf` (`nipa.conf.example`).
- Custom `nipa` CLI: `nipa -a` shows the logo, version, device, maintainer and live system status; `nipa slot|power|status|info|health` manage the appliance.

See [docs/architecture.md](docs/architecture.md) for the full implementation guide
and [docs/flashing-whyred.md](docs/flashing-whyred.md) for the whyred backup,
data migration and fastboot flashing procedure.

## Disclaimer

Nipa is an independent, community-driven educational effort.
All names, trademarks, and logos referenced in this repository belong to their
respective owners and are used only for identification and educational
purposes. See [TRADEMARK](TRADEMARK.md) for details.


## License

Licensed under the GNU General Public License v3.0. See [LICENSE](LICENSE.md).
