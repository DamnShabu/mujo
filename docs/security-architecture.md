# Security architecture

mujō hardens a NixOS desktop in five layers, separating an unencrypted ephemeral OS from a LUKS2-encrypted user data volume. This document explains what each layer protects against, how the layers fit together from boot to suspend, and where every module and option lives.

## At a glance

- **Layered defense:** Five layers cover firmware and boot, kernel and hardware, storage and memory, network and users, and desktop sandboxes.
- **Boot-to-unlock flow:** The system boots unattended into a locked Niri session while your data volume stays closed; entering your password unlocks the volume and reloads full bindings.
- **Memory wipe on sleep:** Suspending freezes user apps to an encrypted swapfile and wipes the LUKS2 volume key from RAM.
- **Modular switches:** Every subsystem is controlled by `security.mujo.*` options, with `security.mujo.enable` as the master switch.

## How the layers fit together

```mermaid
flowchart TB
    L1["1. Firmware and boot"] --> L2["2. Kernel and hardware"]
    L2 --> L3["3. Storage and memory"]
    L3 --> L4["4. Network, users, and audit"]
    L4 --> L5["5. Desktop and app sandboxes"]
```

1. **Power on and boot:** lanzaboote boots a signed kernel and initrd. When a store-signing public key is present, the initrd hashes the booted Nix store closure and halts on a `tty1` warning if anything on disk changed.
2. **Locked session:** `/` mounts as tmpfs, and the system autologins into `niriLocked` (keybindings stripped) behind yami's lock screen while `btrfs_vg/data` stays closed.
3. **Unlock or Guest:** Entering your password opens `btrfs_vg/data`, mounts your data and cache subvolumes, binds `/var/lib/sbctl`, unlocks the login keyring, and reloads Niri with full bindings. Choosing Guest logs into `guest` (uid 1001, no password, not in `wheel`), wiping its home and rebooting on logout.
4. **Suspend:** While locked, `mujo-data-sleep` freezes non-exempt user cgroups, swaps their memory to `/persist/usercache/swapfile`, disables `zram0`, drops caches, and wipes the volume key from RAM with `cryptsetup luksSuspend data`. Waking prompts the lock screen again.

For the full disk and subvolume layout, see the [storage model](storage-model.md).

## Firmware and boot

**What it protects against:** Offline tampering with the kernel, initrd, or Nix store, and unauthorized kernel parameter edits at boot.

**How it works:** lanzaboote replaces GRUB with signed UEFI boot entries, and `mujo-store-sign` signs each bootable generation's closure using keys stored on the encrypted data volume. When the public key is embedded in the repo, the initrd verifies the booted closure before `/sysroot` executes. The `systemd-boot` kernel command-line editor is disabled, and emergency mode still requires `sulogin` authentication.

## Kernel and hardware

**What it protects against:** Kernel exploitation via unused subsystems, heap metadata corruption, unprivileged eBPF/ptrace abuse, and unauthorized Thunderbolt devices.

**How it works:** Unused network protocols, filesystems, FireWire, and Bluetooth kernel modules are blocked from loading. Kernel heap slabs are isolated (`slab_nomerge`) and zeroed on allocation and free, paired with hardened sysctls and a tuned `nix-mineral` compatibility preset. Thunderbolt authorization runs via `bolt`, while early DMA/IOMMU protection stays off by default for GPU stability unless explicitly enabled.

## Storage and memory

**What it protects against:** Plaintext secret leaks to disk, cold-boot RAM extraction while sleeping, and physical tampering while locked.

**How it works:** `/` and `/tmp` live in tmpfs, core dumps are disabled, and assertions guarantee all swap uses random encryption with no hibernation resume device. `mujo-inventory` audits `/persist` and `/proc/swaps` for unencrypted secrets. While locked with the data key still in RAM, `mujo-sentry` watches for anomalous input timing, mouse jigglers, journal auth failures, and new input devices, triggering `mujo-data-sleep` (which wipes the LUKS2 key) at score 100 or after 600 s idle.

## Network, users, and audit

**What it protects against:** Network spoofing, privilege escalation via setuid binaries or unrestricted `sudo`, secret leaks in logs, and unmonitored auth file changes.

**How it works:** The firewall drops pings and logs refused connections, while network sysctls enforce reverse-path filtering, SYN cookies, and redirect/source-route blocks. `sudo` is restricted to `wheel` without I/O transcripts, unnecessary setuid wrappers are removed, and the default umask is `027`. `auditd` watches PAM, shadow, passwd, and sudoers files, and `vulnix`/`lynis`/`sbomnix` profiles are installed for on-demand scans. Network identifier minimization is covered in the [privacy model](privacy-model.md).

## Desktop and app sandboxes

**What it protects against:** Compromised Flatpak apps or guest VMs escaping to your unlocked home directory or host services.

**How it works:** Flatpaks run in bubblewrap with per-app overrides that strip host-spawn D-Bus access, keyring access, and broad filesystem permissions. Session VMs run inside `qemu-jail` (bubblewrap user, ipc, net, uts, and cgroup namespaces plus QEMU seccomp), with `/dev` limited to `/dev/kvm` and the GPU render node, `passt --no-map-gw` blocking host loopback, and SPICE over a local Unix socket with no clipboard or file transfer.

## Reference

### Security modules

All 15 modules in `nixos/security/` are imported by `hostCommon` in `nixos/hosts/main/configuration.nix`.

| Module | Unit / Name | Purpose |
|---|---|---|
| `baseline.nix` | `security-baseline` | Master switch, `protectKernelImage = true`, `polkit.enable = true` |
| `kernel.nix` | `security-kernel` | Module denylist, allocator flags, kernel sysctls |
| `mineral.nix` | `security-mineral` | Tuned `nix-mineral` compatibility preset |
| `boot.nix` | `security-boot` | `mujo-secureboot`, `sbctl`, `tpm2-tools`, `editor = false`, `sulogin` |
| `store-verify.nix` | `security-store-verify` | `mujo-store-sign` and initrd `mujo-store-verify` |
| `storage.nix` | `security-storage` | `mujo-inventory`, tmpfs `/tmp`, no coredumps, encrypted swap assertions |
| `data-lock.nix` | `security-data-lock` | `mujo-data-unlock`, `niriLocked`, `/var/lib/sbctl` bind, `guest` account |
| `data-sleep.nix` | `security-data-sleep` | `mujo-data-sleep`, `mujo-data-wake`, `mujo-data-drop`, `luksSuspend` |
| `sentry/sentry.nix` | `security-sentry` | Sandboxed `mujo-sentry` (`CAP_DAC_READ_SEARCH` + `systemd-journal`) |
| `network.nix` | `security-network` | Firewall defaults (`nixos/core/system-preferences.nix` enables firewall) and sysctls |
| `users.nix` | `security-users` | `wheel`-only `sudo`, disabled `newgrp`/`sg`/`chsh`, `umask 027` |
| `devices.nix` | `security-devices` | IOMMU/early-DMA kernel flags and `services.hardware.bolt` |
| `audit.nix` | `security-audit` | `auditd` auth watches, `/etc/mujo/vulnix-whitelist.toml`, `/etc/lynis/mujo.prf` |
| `privacy.nix` | `security-privacy` | DHCP hostname strip, LLMNR/mDNS off, IPv6 privacy, `dnsOverTls` option |
| `opsec.nix` | `security-opsec` | RAM-only journal and `/var/log`, Tor Browser, `age`, `minisign`, `mujo-photo-anon` ([opsec checklist](opsec.md)) |

<details>
<summary>Full module settings, sysctls, and kernel flags</summary>

- **`baseline.nix`:** `security.protectKernelImage = true`, `lockKernelModules = false` (so runtime drivers still load), `polkit.enable = true`.
- **`kernel.nix`:** Blocks unused protocol, filesystem, FireWire, and Bluetooth modules via `install ... /bin/false`. Sets `slab_nomerge`, `init_on_alloc=1`, `init_on_free=1` (explicitly omitting `page_poison=1` because it disables both). Sysctls: `kptr_restrict=2`, `dmesg_restrict=1`, `unprivileged_bpf_disabled=1`, `bpf_jit_enable=0`, `bpf_jit_harden=2`, `yama.ptrace_scope=1`, `protected_fifos=2`, `protected_regular=2`, `protected_symlinks=1`, `protected_hardlinks=1`, `sysrq=16`, `ldisc_autoload=0`, `kexec_load_disabled=1`, `ftrace_enabled=0`, `oops_limit=100`.
- **`mineral.nix`:** Integrates `inputs.nix-mineral` with `preset = ["compatibility"]`. Disables `filesystems` (for impermanence), `kernel-modules` (handled by `kernel.nix`), `random-mac` (handled by `privacy.nix`), and `slab-debug` (avoids ~1 GB slab overhead). Enables `nix-wheel`, keeps `efipstore` on, sets `sysrq = "none"` (so `kernel.nix`'s `16` applies), and clears `jitterentropy`'s `ExecStartPre`.
- **`boot.nix`:** Installs `mujo-secureboot` (`status`, `verify`, `setup-keys`, `enroll`, `verify-tpm`), `sbctl`, `tpm2-tools`, and `efibootmgr`. Sets `editor = false` on `systemd-boot` and omits `SYSTEMD_SULOGIN_FORCE=1`.
- **`store-verify.nix`:** Active when `boot.lanzaboote.enable` is true. `mujo-store-sign` writes closure hashes to `/nix/var/mujo-store/` using `/var/lib/sbctl/mujo-store.key`. Embeds `nixos/security/store-verify.pub` when present.
- **`storage.nix`:** `Storage = "none"` for `systemd-coredump`, PAM hard `core = 0`, `/tmp` on tmpfs, asserts `randomEncryption` on all `swapDevices` and `boot.resumeDevice == ""`.
- **`network.nix`:** `allowPing = false`, `logRefusedConnections = true`. Sysctls: `rp_filter=1`, `accept_redirects=0`, `send_redirects=0`, `secure_redirects=0`, `accept_source_route=0`, `log_martians=1`, `tcp_syncookies=1`, `tcp_rfc1337=1`, `icmp_echo_ignore_broadcasts=1`, `icmp_ignore_bogus_error_responses=1`.
- **`users.nix`:** `execWheelOnly = true`, `timestamp_timeout=5`, `passwd_tries=3`, no `log_input`/`log_output`, removes setuid wrappers for `newgrp`, `sg`, `chsh`, sets `umask 027`.
- **`devices.nix`:** `dmaProtection = false` appends `intel_iommu=off efi=no_disable_early_pci_dma` at order 2000 so other modules cannot enable it implicitly.
- **`audit.nix`:** `auditd` watches `/etc/pam.d/`, `/etc/shadow`, `/etc/passwd`, and `/etc/sudoers`.

</details>

### Configuration options

<details>
<summary>Full security.mujo.* options table</summary>

| Option | Default | Defined in | Effect |
|---|---|---|---|
| `security.mujo.enable` | `true` | `baseline.nix` | Master switch for all mujō security modules |
| `security.mujo.kernel.enable` | `true` | `baseline.nix` | Kernel module denylist, allocator flags, and sysctls |
| `security.mujo.boot.enable` | `true` | `baseline.nix` | `mujo-secureboot`, `systemd-boot` editor lock, `sulogin` |
| `security.mujo.boot.secureBoot` | `false` (`true` on `main`) | `boot.nix` (`_boot.nix`) | Replaces GRUB with lanzaboote signed boot |
| `security.mujo.storage.enable` | `true` | `baseline.nix` | `mujo-inventory`, tmpfs `/tmp`, coredump and swap controls |
| `security.mujo.storage.encryptedSwap` | `true` | `storage.nix` | Asserts `randomEncryption` on all `swapDevices` and no `resumeDevice` |
| `security.mujo.storage.coredumpDisabled` | `true` | `storage.nix` | Sets `Storage = "none"` and PAM hard `core = 0` |
| `security.mujo.network.enable` | `true` | `baseline.nix` | Firewall defaults and network stack sysctls |
| `security.mujo.users.enable` | `true` | `baseline.nix` | `wheel`-only `sudo`, disabled `newgrp`/`sg`/`chsh`, `umask 027` |
| `security.mujo.devices.enable` | `true` | `baseline.nix` | IOMMU policy and `bolt` daemon |
| `security.mujo.devices.dmaProtection` | `false` | `devices.nix` | Enables `intel_iommu=on` and `efi=disable_early_pci_dma` |
| `security.mujo.devices.iommuPassthrough` | `false` | `devices.nix` | Adds `iommu=pt` when `dmaProtection` is also `true` |
| `security.mujo.audit.enable` | `true` | `baseline.nix` | `auditd` rules and `vulnix`/`lynis` profiles |
| `security.mujo.privacy.enable` | `true` | `baseline.nix` | Network identifier minimization |
| `security.mujo.privacy.genericMachineId` | `true` | `privacy.nix` | Shared `/etc/machine-id` on every install, not persisted |
| `security.mujo.privacy.dnsOverTls` | `false` | `privacy.nix` | Forces `DNSOverTLS=yes` in `systemd-resolved` (off for Mullvad) |
| `security.mujo.mineral.enable` | `security.mujo.enable` | `mineral.nix` | Enables the tuned `nix-mineral` compatibility preset |
| `security.mujo.opsec.enable` | `security.mujo.enable` | `opsec.nix` | Master switch for the two settings below |
| `security.mujo.opsec.volatileLogs` | `true` | `opsec.nix`, `impermanence.nix` | `Storage=volatile` journal; `/var/log` no longer persisted to `/persist/system` |
| `security.mujo.opsec.tools` | `true` | `opsec.nix` | Installs `tor-browser`, `age`, `minisign`, `mujo-photo-anon` |

</details>
