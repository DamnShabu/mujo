# Physical Security & Verified Boot

This document covers how mujō protects the boot chain, keeps the data volume locked until you authenticate, wipes keys on suspend, and defends against physical hardware access.

## 1. Boot Chain and Lock-Screen Unlock

Boot starts unattended on an unencrypted system volume while user data stays closed on `btrfs_vg/data` (`nixos/hosts/main/_boot.nix`, `nixos/security/data-lock.nix`). Autologin brings up `niri` with key bindings stripped (`niriLocked`) behind `yami`'s lock screen, so no user process runs before authentication.

```mermaid
sequenceDiagram
  participant FW as "UEFI Firmware"
  participant LZ as "Lanzaboote + Initrd"
  participant DM as "niri + yami (locked)"
  participant Helper as "mujo-data-unlock@ (root)"
  participant Vol as "btrfs_vg/data (LUKS2)"

  FW->>LZ: Verify signed EFI stub
  LZ->>LZ: Verify /nix closure (store-verify)
  LZ->>DM: Boot tmpfs /, touch /run/mujo/data-locked
  DM->>DM: Start niriLocked + yami lock screen
  DM->>Helper: Password via /run/mujo-unlock.sock
  Helper->>Vol: cryptsetup open + start mujo-data.target
  Vol-->>Helper: Mount userdata, usercache, /var/lib/sbctl
  Helper-->>DM: ok
  DM->>DM: Unlock keyring, reload full niri config
```

### Unlock and Guest Flow

- **Primary unlock (`nixos/security/data-lock.nix`, `nixos/desktop/yami-data-unlock.patch`)**: While `/run/mujo/data-locked` exists, `yami` pipes the password to `/run/current-system/sw/bin/mujo-data-unlock` (a fixed root-owned path) instead of PAM. The client sends it over `/run/mujo-unlock.sock` to `mujo-data-unlock@.service`, which opens `/dev/btrfs_vg/data`, starts `mujo-data.target` (mounting `/persist/userdata`, `/persist/usercache`, `/var/lib/sbctl`, and home bind mounts), and clears `/run/mujo/data-locked`. The client then unlocks `gnome-keyring-daemon`, restarts user services that started on the empty home, and loads the full `niri` config.
- **Guest account (`uid 1001`)**: Clicking **guest** on the lock screen sends a request to `/run/mujo-guest-next.sock` (`/run/mujo/guest-next`) and logs out of `niri`. `greetd` starts `guest` (`uid 1001`, no password, no `wheel`, no subuids, home on `tmpfs`). When `guest` logs out, `mujo-guest-wipe` kills any leftover processes, wipes `/home/guest` and `/tmp` files, and reboots so nothing in RAM survives.
- **Password changes**: `passwd` (`security.pam.services.passwd`) requires `data` to be open and updates `/persist/passwd` (`yescrypt`, 11 rounds) alongside the LUKS2 `data` passphrase, preserving any non-password token slots.

### Suspend and Sentry Flow

When the screen is locked (`yami-locked`), `mujo-data-sleep` (`nixos/security/data-sleep.nix`) pushes user memory to an encrypted swapfile and wipes the data key from RAM before the machine sleeps:

```mermaid
sequenceDiagram
  participant Sys as "sleep.target"
  participant Sleep as "mujo-data-sleep"
  participant Vol as "LUKS2 data + swapfile"
  participant Wake as "mujo-data-wake"

  Sys->>Sleep: Pre-sleep hook (requires yami-locked)
  Sleep->>Sleep: Set memory.swap.max=0 on system & lock screen
  Sleep->>Vol: swapon /persist/usercache/swapfile, swapoff zram0
  Sleep->>Sleep: Freeze app cgroups, reclaim pages to swapfile
  Sleep->>Vol: sync, drop_caches, cryptsetup luksSuspend data
  Note over Vol: Data key wiped from RAM during sleep
  Wake->>Vol: Lock-screen password -> cryptsetup luksResume data
  Wake->>Wake: Thaw app cgroups, restore zram0, swapoff swapfile
```

System services and the lock screen (`niri`, `yami-shell`, `dbus`, `gvfs-daemon`) stay in RAM with `memory.swap.max = 0` so they never block on the suspended volume. Logging out while suspended triggers `mujo-data-drop` (`dmsetup wipe_table data`) so frozen programs fail I/O and exit cleanly.

While the screen is locked with the data key still in RAM, `mujo-sentry` (`nixos/security/sentry/sentry.nix`) monitors input timing, wrong passwords, and newly plugged input devices, triggering `mujo-data-sleep` if an anomaly score crosses its threshold or after 600 s idle.

## 2. Boot Hardening

- **Lanzaboote (`nixos/hosts/main/_boot.nix`, `nixos/security/boot.nix`)**: `security.mujo.boot.secureBoot = true` replaces GRUB with a signed EFI stub. Keys live on the encrypted data volume (`/persist/userdata/sbctl`, bind-mounted to `/var/lib/sbctl` only while open). `autoGenerateKeys` and `autoEnrollKeys` generate and stage keys automatically after the first unlock; once `/boot/loader/keys/auto/db.auth` exists, the `lzbt` wrapper refuses to install if `data` is locked rather than writing unsigned images.
- **Bootloader lockout**: `boot.loader.systemd-boot.editor = false` disables kernel command-line editing at boot, and `loader.timeout = 0` skips the menu (hold `Space` during boot to pick a generation).
- **Emergency mode**: `systemd.enableEmergencyMode = true` stays on with `sulogin` prompting for the root password. `SYSTEMD_SULOGIN_FORCE` is never set (setting it would bypass the password prompt).
- **Kernel lockdown**: Off by default. Nixpkgs signs kernel modules, but lanzaboote builds its EFI stub from bootspec's original kernel without those module certificates; enabling `lockdown=integrity` or `module.sig_enforce=1` without rebuilding the kernel image would block `nvme`, `dm_crypt`, and `btrfs` in the initrd.

## 2a. Secure Boot Enrolment Runbook

Everything on the Linux side is automated in `nixos/hosts/main/_boot.nix`. After the first unlock of a fresh install, `generate-sb-keys.service` and `prepare-sb-auto-enroll.service` (triggered by `mujo-data.target`) create keys in `/var/lib/sbctl`, export `PK.auth`, `KEK.auth`, and `db.auth` to `/boot/loader/keys/auto` (including Microsoft's certificates, which the RX 9060 XT's option ROM needs for display), and re-sign the ESP.

Verify the Linux side after unlocking:

```bash
systemctl status generate-sb-keys prepare-sb-auto-enroll   # both "active (exited)"
ls /boot/loader/keys/auto                                  # PK.auth KEK.auth db.auth
pkexec sbctl verify                                        # every EFI file signed
```

Complete the firmware side in one visit to UEFI setup (ASUS TUF Z790):

1. **Setup Mode**: Go to *Boot -> Secure Boot -> Key Management -> Clear Secure Boot Keys*, save, and reboot. `systemd-boot` (`secure-boot-enroll force`) enrolls the `.auth` files automatically and reboots.
2. **Enforce and lock down**: Set *OS Type* to *Windows UEFI mode* (enforcing), set a UEFI firmware setup password, and disable booting from external USB media. Confirm in Linux:

```bash
mujo-secureboot status     # expect: Secure Boot State: ENABLED (Enforcing)
```

**Rollback**: If the machine fails to boot after enabling enforcement, enter firmware setup and set *OS Type* back to *Other OS* (Secure Boot off). To revert to GRUB, set `security.mujo.boot.secureBoot = false` and rebuild from a working generation or installer chroot.

## 2b. Root Volume Encryption Runbook

By default (`encryptRoot = false` in `nixos/hosts/main/disko.nix`), `btrfs_vg/root` is unencrypted. An attacker with physical access to the SSD can read `/persist/passwd` or modify `/nix/store`. Setting `encryptRoot = true` wraps `btrfs_vg/root` in LUKS2 unlocked in the initrd by the TPM (PCR 7, bound to our Secure Boot keys).

**Before starting**: Back up `/persist` to an encrypted external drive, and prepare a Fedora or Ubuntu live USB (they boot with Secure Boot on; the NixOS ISO does not).

1. Set `encryptRoot = true` in `nixos/hosts/main/disko.nix` and run `pkexec nixos-rebuild boot --flake /home/user/nixconf#main`.
2. Boot the live USB and encrypt `btrfs_vg/root` in place (use a long offline recovery passphrase):
   ```bash
   vgchange -ay btrfs_vg
   mount /dev/btrfs_vg/root /mnt && btrfs filesystem resize -64M /mnt && umount /mnt
   cryptsetup reencrypt --encrypt --type luks2 --reduce-device-size 32M /dev/btrfs_vg/root
   cryptsetup open /dev/btrfs_vg/root root
   mount /dev/mapper/root /mnt && btrfs filesystem resize max /mnt && umount /mnt
   ```
3. Boot the new generation using the recovery passphrase.
4. Rotate the login/data password with `passwd` (while `data` is open) so the old hash previously on `/persist/passwd` is invalidated.
5. Seal the root volume to TPM 2.0 PCR 7 and add a recovery key:
   ```bash
   sudo systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7 /dev/btrfs_vg/root
   sudo systemd-cryptenroll --recovery-key /dev/btrfs_vg/root
   ```
6. Reboot (unattended) and run `mujo-inventory`.

**Rollback**: Before step 2, select the previous generation in the boot menu. After step 2, keep `encryptRoot = true` and repair from the live USB with `cryptsetup open` using the recovery passphrase.

## 2c. Store Tamper Check

`nixos/security/store-verify.nix` detects offline modifications to the booted `/nix/store` closure without encrypting the root volume.

On every `lzbt install` while `data` is open, `mujo-store-sign` hashes each bootable generation's closure (file types, modes, symlink targets, contents) into `/nix/var/mujo-store/<toplevel>` and signs it with `/var/lib/sbctl/mujo-store.key` (ed25519). When `nixos/security/store-verify.pub` is present in the repo, the signed initrd embeds it and runs `mujo-store-verify` before anything from disk executes, writing `ok` or `TAMPERED: ...` to `/run/mujo-store-verify`. On mismatch, missing manifest, or invalid signature, boot halts on a `tty1` warning until `Enter` is pressed.

**Enable** (active when `nixos/security/store-verify.pub` exists):

1. Rebuild once with `data` unlocked to generate `/var/lib/sbctl/mujo-store.key`.
2. Export the public key, stage it, and rebuild:
   ```bash
   sudo openssl pkey -in /var/lib/sbctl/mujo-store.key -pubout > nixos/security/store-verify.pub
   git add nixos/security/store-verify.pub
   ```
3. Prune older generations whose initrds lack the check (`nh clean all --keep 1`).

**If the warning appears**: Do not enter your password. Shut down and inspect the disk from a live USB (rebuilding in place would sign modified files). To rotate keys, delete `/nix/var/mujo-store` and `/var/lib/sbctl/mujo-store.key`, then repeat the steps above.

**Scope**: Only the booted store closure is verified. `/persist/system`, `persistence.plain`, `/persist/passwd`, and Flatpaks remain readable and writable offline; the check relies on enforced Secure Boot and a firmware password (§2a) so an attacker cannot swap the initrd. Offline self-check: `bash nixos/security/store-verify-check.sh`.

## 3. Hardware and Physical Extraction Defenses

### DMA Protection (`nixos/security/devices.nix`)

`security.mujo.devices.dmaProtection` is `false` by default, and `devices.nix` appends `intel_iommu=off efi=no_disable_early_pci_dma` at order `2000` so no preset can enable them implicitly. Both options act during early device initialization, where they risk a black screen on this machine's Intel/RX 9060 XT combination, and this motherboard does not opt into DMAR platform protection. `services.hardware.bolt.enable = true` remains active for Thunderbolt device authorization.

### USBGuard (`nixos/hosts/main/_usbguard.nix`)

USBGuard enforces `presentDevicePolicy = "apply-policy"`, `insertedDevicePolicy = "apply-policy"`, and `implicitPolicyTarget = "block"`. Hubs (`09:*:*`), mass storage (`08:*:*`), and plain HID keyboards/mice (`03:*:*`) are allowed by interface class so input works at the lock screen; specific composite devices are allowlisted by vendor/product ID, descriptor hash, and interface list.

Any other device is blocked and `usbguard-notify` shows a desktop notification with an **Allow** button (and a warning if the device exposes a keyboard interface). IPC access (`Devices=listen,modify`) is granted only to the primary user's UID, never to `guest` (`uid 1001`).

### Removed-SSD Exposure

| Target | Observable on Removed SSD | Protection Status |
|---|---|---|
| **ESP (`/boot`)** | Signed EFI stubs, kernels, initrds, `.auth` files | Protected (public binaries; `umask=0077`) |
| **`/nix` subvolume** | Public Nix store packages | Protected (public binaries; closure verified by §2c) |
| **`/persist/system`, `userplain`, `passwd`** | System state, shell look, `yescrypt` login hash | Unprotected (plain btrfs; use §2b to encrypt) |
| **LUKS2 `data` volume** | Home, SSH keys, browser/Flatpak data, `/var/lib/sbctl`, suspend swapfile | Protected (LUKS2 with login password; wiped on sleep) |
| **`/` and `zram`** | Ephemeral runtime state | Protected (RAM only; lost on power-off) |
