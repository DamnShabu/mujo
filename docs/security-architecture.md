# Mujo Security Architecture

Mujo is a declarative NixOS desktop hardened in layers. This document gives the system design, components, and information flow.

---

## 1. System Architecture Overview

```
                         ┌─────────────────────────────┐
                         │       PHYSICAL MACHINE      │
                         │    UEFI 2.7+ with TPM 2.0   │
                         │   Secure Boot (lanzaboote)  │
                         └──────────────┬──────────────┘
                                        │
                                 signed boot
                                        │
                         ┌──────────────▼──────────────┐
                         │          MUJO HOST          │
                         │                             │
                         │  • Ephemeral tmpfs root     │
                         │  • Hardened Linux kernel    │
                         │  • Plain /persist (system)  │
                         └──────────────┬──────────────┘
                                        │
                              lock-screen password
                                        │
                         ┌──────────────▼──────────────┐
                         │      USER DATA (LUKS2)      │
                         │  /persist/userdata, -cache  │
                         │  login keyring unlocked too │
                         └──────────────┬──────────────┘
                                        │
                                XDG Portals / IPC
                                        │
                         ┌──────────────▼──────────────┐
                         │     DESKTOP INTEGRATION     │
                         │   Niri / Wayland, yami      │
                         │    XDG Desktop Portals      │
                         └─────────────────────────────┘
```

---

## 2. Core Subsystems

### 2.1 Boot Chain & Host Integrity
- **Signed boot**: lanzaboote signs every generation with our own keys (`nixos/hosts/main/_boot.nix`); the firmware enforces it once §2a of `docs/physical-security.md` is done.
- **Store tamper check**: on each bootloader install while the data volume is open, `mujo-store-sign` hashes each bootable generation's closure into `/nix/var/mujo-store/` and signs it with `/var/lib/sbctl/mujo-store.key` (`nixos/security/store-verify.nix`). With `nixos/security/store-verify.pub` present, the signed initrd (`mujo-store-verify`) re-hashes the booted closure before anything from disk runs and stops on a tty1 warning if it changed (`docs/physical-security.md` §2c).
- **Ephemeral root**: `/` is `tmpfs` (`size=25%`); untracked modifications vanish on reboot.
- **Impermanence**: only explicitly declared paths are bind-mounted from `/persist`.

### 2.2 Storage
- **The system is plain, user data is encrypted.** `persistence.data`/`.cache` live on the LUKS2 volume `btrfs_vg/data`, opened by the lock screen's password (`nixos/security/data-lock.nix`), which also unlocks the login keyring. Details: `docs/storage-model.md`.
- **Suspend key wipe**: swap is `zram` plus `/persist/usercache/swapfile` on the data volume while open (`nixos/security/data-sleep.nix`; the 16G disk swap partition in `nixos/hosts/main/disko.nix` is unused). On suspend, non-exempt user programs are frozen and reclaimed to the swapfile, `zram0` is turned off, page caches are dropped, and `cryptsetup luksSuspend data` wipes the volume key from RAM; wake prompts the lock screen (`mujo-data-unlock` → `luksResume` + `mujo-data-wake`).
- **Lock-screen sentry**: while the screen is locked and the data key is in RAM, `mujo-sentry` (`nixos/security/sentry/sentry.nix`, `sentry.py`) scores input timing, wrong lock-screen passwords, and newly plugged input devices, triggering `mujo-data-sleep.service` at threshold and suspending after 600 s locked.
- **Guest**: the lock and login screens' "guest" starts a separate account (`guest`, uid 1001, no password, not wheel), whose home is wiped and the machine rebooted at logout. The owner's data stays closed.

### 2.3 Application Runtimes
- **Native & Flatpak**: native applications run with the user's full access. Flatpaks keep their bubblewrap sandbox, narrowed per app in `nixos/apps/flatpak.nix` (no `flatpak-spawn --host`, no keyring, no home where an app does not need it).
- **Session VMs**: `nixos/apps/virt.nix` uses `qemu:///session` (user is not in `libvirtd`) with QEMU inside a `bubblewrap` jail (`qemu-jail`: user/ipc/net/uts/cgroup namespaces, no network, `/dev` restricted to `/dev/kvm` and the GPU render node, `$HOME` restricted to `~/.local/share/libvirt/images` and `~/.config/libvirt/qemu`) plus QEMU's `-sandbox` seccomp filter (`spawn=allow` for Venus `virgl_render_server`); `passt` runs outside the jail with `--no-map-gw` and DNS forwarded to `198.18.0.53`, and SPICE uses a Unix socket without clipboard or file transfer.

### 2.4 Privilege
- `sudo` always asks: `nixos-rebuild` is root-equivalent, so there is no passwordless rule.
- polkit requires admin auth for linger, loop setup, Flatpak system installs and Thunderbolt authorization (`nixos/desktop/desktop.nix`).

### 2.5 Desktop Portals
Standard XDG Desktop Portals (`xdg-desktop-portal-gtk`, `xdg-desktop-portal-gnome`) mediate file picking, screen capture and camera/microphone for Flatpaks.

---

## 3. User Experience

1. **Power On** → signed boot (and initrd closure check), autologin into a locked session.
2. **Unlock** → one password opens the data volume, the session and the keyring.
3. **Suspend** → freezes user programs to the data swapfile and wipes the volume key; wake prompts the lock screen.
4. **Apps** → native and Flatpak windows share Niri workspaces; VMs run jailed in `qemu:///session`.
5. **Updates** → atomic NixOS generations (manifests signed on install while data is open); a bad one is rolled back from the boot menu.

---

## 4. Security Modules

Imported by `nixos/hosts/main/configuration.nix`:

| Module | Path | Role |
|---|---|---|
| `security-baseline` | `nixos/security/baseline.nix` | `security.mujo.*` switches, `protectKernelImage`, polkit |
| `security-kernel` | `nixos/security/kernel.nix` | sysctls, `init_on_alloc`/`init_on_free`, `slab_nomerge`, denied kernel modules |
| `security-boot` | `nixos/security/boot.nix` | `mujo-secureboot`, bootloader editor lock, emergency `sulogin` |
| `security-storage` | `nixos/security/storage.nix` | `mujo-inventory`, `tmpfs` `/tmp`, `Storage=none` coredumps, `encryptedSwap` assertion |
| `security-data-lock` | `nixos/security/data-lock.nix` | LUKS2 `data` unlock/close, PAM key sync, guest account & wipe |
| `security-data-sleep` | `nixos/security/data-sleep.nix` | freeze user programs to `/persist/usercache/swapfile`, `luksSuspend` on sleep |
| `security-sentry` | `nixos/security/sentry/sentry.nix` | `mujo-sentry` input/password anomaly scoring and idle suspend while locked |
| `security-store-verify` | `nixos/security/store-verify.nix` | closure manifest signing (`lzbt`) and initrd verification (`store-verify.pub`) |
| `security-network` | `nixos/security/network.nix` | firewall defaults, anti-spoofing and redirect sysctls |
| `security-users` | `nixos/security/users.nix` | wheel-only `sudo` (5 min timeout), disabled `newgrp`/`sg`/`chsh`, `umask 027` |
| `security-devices` | `nixos/security/devices.nix` | IOMMU / early-DMA policy (`dmaProtection = false`), `bolt` |
| `security-audit` | `nixos/security/audit.nix` | `auditd` PAM/passwd/sudoers watches, `vulnix-whitelist.toml`, `lynis-mujo.prf` |
| `security-privacy` | `nixos/security/privacy.nix` | networkd/NM MAC and hostname privacy, LLMNR/mDNS off |
| `security-mineral` | `nixos/security/mineral.nix` | `nix-mineral` compatibility preset tuned for Mujo |
