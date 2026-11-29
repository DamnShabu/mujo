# Security Architecture

Mujō hardens a NixOS desktop in layers, separating an unencrypted ephemeral OS from a LUKS2-encrypted user data volume. This document maps those layers, explains each `nixos/security/*.nix` module, and lists the `security.mujo.*` options that control them.

## 1. Layered Design

```mermaid
flowchart TB
    L1["1. Firmware & Boot\nlanzaboote (hosts/main/_boot.nix), boot.nix, store-verify.nix"]
    L2["2. Kernel & Hardware\nbaseline.nix, kernel.nix, mineral.nix, devices.nix, _usbguard.nix"]
    L3["3. Storage & Memory\nstorage.nix, data-lock.nix, data-sleep.nix, sentry.nix"]
    L4["4. Network, Users & Audit\nnetwork.nix, privacy.nix, users.nix, audit.nix"]
    L5["5. Desktop & App Sandboxes\nNiri / yami, Flatpak overrides (flatpak.nix), qemu-jail (virt.nix)"]

    L1 --> L2 --> L3 --> L4 --> L5
```

1. **Power on & boot:** `lanzaboote` boots a signed kernel and initrd (`nixos/hosts/main/_boot.nix`). When `nixos/security/store-verify.pub` is present, the initrd hashes the booted Nix store closure and halts on a `tty1` warning if anything on disk changed (`nixos/security/store-verify.nix`).
2. **Locked session:** `/` mounts as `tmpfs`, and the system autologins into `niriLocked` (keybindings stripped) behind `yami`'s lock screen while `btrfs_vg/data` stays closed (`nixos/security/data-lock.nix`).
3. **Unlock:** Entering the user password opens `btrfs_vg/data`, mounts `userdata` and `usercache`, binds `/var/lib/sbctl` (Secure Boot and store-signing keys), unlocks the login keyring, and reloads `niri` with full bindings. Choosing **Guest** instead logs into `guest` (uid 1001, no password, not `wheel`), wiping its home and rebooting on logout.
4. **Suspend:** While locked, `mujo-data-sleep` freezes non-exempt user cgroups, swaps their memory to `/persist/usercache/swapfile`, disables `zram0`, drops caches, and runs `cryptsetup luksSuspend data` to wipe the volume key from RAM (`nixos/security/data-sleep.nix`). Wake prompts the lock screen again.

For the full disk and subvolume layout, see [docs/storage-model.md](storage-model.md).

## 2. Security Modules (`nixos/security/*.nix`)

All 14 modules below are imported by `hostCommon` in `nixos/hosts/main/configuration.nix`.

| Module | Purpose & Key Settings |
|---|---|
| `baseline.nix` (`security-baseline`) | Declares `security.mujo.enable` and the per-subsystem `.enable` switches. Sets `security.protectKernelImage = true`, `lockKernelModules = false` (so runtime drivers still load), and `polkit.enable = true`. |
| `kernel.nix` (`security-kernel`) | Blocks unused protocol, filesystem, FireWire, and Bluetooth modules via `install ... /bin/false`. Sets `slab_nomerge`, `init_on_alloc=1`, `init_on_free=1` (explicitly omitting `page_poison=1` because it disables both). Hardens sysctls: `kptr_restrict=2`, `dmesg_restrict=1`, `unprivileged_bpf_disabled=1`, `bpf_jit_enable=0`, `bpf_jit_harden=2`, `yama.ptrace_scope=1`, `protected_fifos/regular=2`, `protected_symlinks/hardlinks=1`, `sysrq=16`, `ldisc_autoload=0`, `kexec_load_disabled=1`, `ftrace_enabled=0`, and `oops_limit=100`. |
| `mineral.nix` (`security-mineral`) | Integrates `inputs.nix-mineral` with `preset = ["compatibility"]`. Disables `filesystems` (for impermanence) and `kernel-modules` (handled by `kernel.nix`), enables `nix-wheel`, keeps `efipstore` on, sets `sysrq = "none"` (so `kernel.nix`'s `16` applies), disables `random-mac` (handled by `privacy.nix`), disables `slab-debug` (avoids ~1 GB slab overhead), and clears `jitterentropy`'s `ExecStartPre`. |
| `boot.nix` (`security-boot`) | Installs `mujo-secureboot` (`status`, `verify`, `setup-keys`, `enroll`, `verify-tpm`), `sbctl`, `tpm2-tools`, and `efibootmgr`. Disables the `systemd-boot` kernel command-line editor (`editor = false`) and keeps emergency mode enabled with `sulogin` authentication (no `SYSTEMD_SULOGIN_FORCE=1`). |
| `store-verify.nix` (`security-store-verify`) | Active when `boot.lanzaboote.enable` is true. `mujo-store-sign` hashes each bootable generation's closure into `/nix/var/mujo-store/` using `/var/lib/sbctl/mujo-store.key`. When `nixos/security/store-verify.pub` exists, the initrd embeds it and runs `mujo-store-verify` before `/sysroot` executes. |
| `storage.nix` (`security-storage`) | Installs `mujo-inventory` to audit `/persist` and `/proc/swaps` for plaintext secrets. Backs `/tmp` with `tmpfs`, disables persistent core dumps (`Storage = "none"` + PAM hard `core = 0`), and asserts that all `swapDevices` use `randomEncryption` with `boot.resumeDevice == ""`. |
| `data-lock.nix` (`security-data-lock`) | Manages LUKS2 `btrfs_vg/data` unlock (`mujo-data-unlock` + `pam_exec`), `niriLocked` startup, `/var/lib/sbctl` binding, keyring unlock, and the ephemeral `guest` account. |
| `data-sleep.nix` (`security-data-sleep`) | Provides `mujo-data-sleep`, `mujo-data-wake`, and `mujo-data-drop` (for logging out while suspended) to freeze user apps to `/persist/usercache/swapfile` and wipe the LUKS2 key with `luksSuspend` on sleep. |
| `sentry/sentry.nix` (`security-sentry`) | Runs `mujo-sentry` (`nixos/security/sentry/sentry.py`) in a tightly sandboxed systemd unit (`CAP_DAC_READ_SEARCH` + `systemd-journal` only). Armed only while locked with the data key in RAM; scores input timing anomalies, mouse jigglers, journal auth failures, and new input devices, triggering `mujo-data-sleep` at score 100 or suspending after 600 s idle. |
| `network.nix` (`security-network`) | Configures firewall defaults (`allowPing = false`, `logRefusedConnections = true`; `firewall.enable` lives in `nixos/core/system-preferences.nix`) and sysctls (`rp_filter=1`, `accept_redirects=0`, `send_redirects=0`, `secure_redirects=0`, `accept_source_route=0`, `log_martians=1`, `tcp_syncookies=1`, `tcp_rfc1337=1`, `icmp_echo_ignore_broadcasts=1`, `icmp_ignore_bogus_error_responses=1`). |
| `users.nix` (`security-users`) | Restricts `sudo` to `wheel` (`execWheelOnly = true`, `timestamp_timeout=5`, `passwd_tries=3`, no `log_input`/`log_output`), disables setuid wrappers for `newgrp`, `sg`, and `chsh`, and sets `umask 027`. |
| `devices.nix` (`security-devices`) | Owns IOMMU and early-DMA policy (`dmaProtection = false` appends `intel_iommu=off efi=no_disable_early_pci_dma` at order 2000 so other modules cannot enable it implicitly) and enables `services.hardware.bolt` for Thunderbolt authorization. |
| `audit.nix` (`security-audit`) | Enables `auditd` with watches on `/etc/pam.d/`, `/etc/shadow`, `/etc/passwd`, and `/etc/sudoers`. Installs `/etc/mujo/vulnix-whitelist.toml` and `/etc/lynis/mujo.prf` for on-demand `vulnix`, `lynis`, and `sbomnix`/`grype` scans. |
| `privacy.nix` (`security-privacy`) | Strips DHCP hostnames in `systemd-networkd`, disables `LLMNR` and `MulticastDNS` in `systemd-resolved`, enables RFC 4941/7217 IPv6 privacy addressing, and provides `dnsOverTls`. |

## 3. `security.mujo.*` Options

| Option | Default | Defined in | Effect |
|---|---|---|---|
| `security.mujo.enable` | `true` | `baseline.nix` | Master switch for all mujō security modules |
| `security.mujo.kernel.enable` | `true` | `baseline.nix` | Kernel module denylist, allocator flags, and sysctls |
| `security.mujo.boot.enable` | `true` | `baseline.nix` | `mujo-secureboot`, `systemd-boot` editor lock, `sulogin` |
| `security.mujo.boot.secureBoot` | `false` (`true` on `main`) | `boot.nix` (`_boot.nix`) | Replaces GRUB with `lanzaboote` signed boot |
| `security.mujo.storage.enable` | `true` | `baseline.nix` | `mujo-inventory`, `tmpfs` `/tmp`, coredump & swap controls |
| `security.mujo.storage.encryptedSwap` | `true` | `storage.nix` | Asserts `randomEncryption` on all `swapDevices` and no `resumeDevice` |
| `security.mujo.storage.coredumpDisabled` | `true` | `storage.nix` | Sets `Storage = "none"` and PAM hard `core = 0` |
| `security.mujo.network.enable` | `true` | `baseline.nix` | Firewall defaults and network stack sysctls |
| `security.mujo.users.enable` | `true` | `baseline.nix` | `wheel`-only `sudo`, disabled `newgrp`/`sg`/`chsh`, `umask 027` |
| `security.mujo.devices.enable` | `true` | `baseline.nix` | IOMMU policy and `bolt` daemon |
| `security.mujo.devices.dmaProtection` | `false` | `devices.nix` | Enables `intel_iommu=on` and `efi=disable_early_pci_dma` |
| `security.mujo.devices.iommuPassthrough` | `false` | `devices.nix` | Adds `iommu=pt` when `dmaProtection` is also `true` |
| `security.mujo.audit.enable` | `true` | `baseline.nix` | `auditd` rules and `vulnix`/`lynis` profiles |
| `security.mujo.privacy.enable` | `true` | `baseline.nix` | Network identifier minimization |
| `security.mujo.privacy.dnsOverTls` | `false` | `privacy.nix` | Forces `DNSOverTLS=yes` in `systemd-resolved` (off for Mullvad) |
| `security.mujo.mineral.enable` | `security.mujo.enable` | `mineral.nix` | Enables the tuned `nix-mineral` compatibility preset |
