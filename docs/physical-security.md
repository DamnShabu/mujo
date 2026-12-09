# Physical security and verified boot

mujō boots unattended into a locked desktop, keeps your personal data encrypted until you enter your password, and wipes the encryption key from memory before sleeping. This guide explains how boot, unlock, and sleep work, then walks through enabling firmware Secure Boot, encrypting the root volume, verifying the Nix store at boot, and configuring hardware defenses.

## At a glance

- Boot starts on an unencrypted system volume and opens Niri in a locked state behind yami.
- Typing your password at the lock screen unlocks the LUKS2 data volume, mounts your home directory, and reloads full Niri.
- Suspend moves user memory to an encrypted swapfile and wipes the data key from RAM; `mujo-sentry` triggers sleep on suspicious input or after 10 minutes idle.
- Lanzaboote signs EFI boot images with keys stored on the encrypted data volume.
- USBGuard blocks unknown USB devices by default; DMA protection is off by default on `main` to avoid early-boot black screens.

## How booting and unlocking work

Boot starts unattended on the unencrypted system volume while `btrfs_vg/data` stays closed. Autologin starts Niri with key bindings stripped (`niriLocked`) behind yami's lock screen, so no user process runs before you authenticate.

```mermaid
sequenceDiagram
  participant FW as UEFI Firmware
  participant Boot as Lanzaboote & Initrd
  participant Lock as Niri & yami (locked)
  participant Unlock as mujo-data-unlock
  participant Data as LUKS2 Data Volume

  FW->>Boot: Verify signed EFI stub
  Boot->>Boot: Verify Nix store closure
  Boot->>Lock: Boot tmpfs root, lock data
  Lock->>Unlock: Send password via socket
  Unlock->>Data: Open volume and mount data
  Unlock-->>Lock: Ready
  Lock->>Lock: Unlock keyring, load full Niri
```

While `/run/mujo/data-locked` exists, yami pipes your password to `/run/current-system/sw/bin/mujo-data-unlock` instead of PAM. That helper sends it over `/run/mujo-unlock.sock` to `mujo-data-unlock@.service`, which opens `/dev/btrfs_vg/data`, starts `mujo-data.target` (mounting `/persist/userdata`, `/persist/usercache`, `/var/lib/sbctl`, and home bind mounts), and removes `/run/mujo/data-locked`. The client then unlocks `gnome-keyring-daemon`, restarts user services that started on the empty home, and loads the full Niri config.

### Guest sessions and password changes

- **Guest account**: Clicking **guest** on the lock screen sends a request to `/run/mujo-guest-next.sock` (`/run/mujo/guest-next`) and logs out of Niri. `greetd` starts `guest` (`uid 1001`, no password, no `wheel`, no subuids, `tmpfs` home). On logout, `mujo-guest-wipe` kills leftover processes, wipes `/home/guest` and `/tmp` files, and reboots so nothing in RAM survives.
- **Password changes**: Running `passwd` requires `data` to be open and updates `/persist/passwd` (`yescrypt`, 11 rounds) alongside the LUKS2 `data` passphrase, preserving non-password token slots.

## How suspend and sentry protect memory

While the screen is locked (`yami-locked`), the data key is still in RAM. On suspend, `mujo-data-sleep` moves user memory to `/persist/usercache/swapfile` on the encrypted volume and wipes the key before the machine sleeps.

```mermaid
sequenceDiagram
  participant Sleep as Sleep / Sentry
  participant Apps as User Apps & zram
  participant Vol as LUKS2 Data & Swapfile
  participant Wake as Lock Screen Wake

  Sleep->>Apps: Disable zram, freeze app cgroups
  Apps->>Vol: Reclaim pages to swapfile
  Sleep->>Vol: Sync, drop caches, wipe key (luksSuspend)
  Note over Vol: Data key wiped from RAM
  Wake->>Vol: Password resumes volume (luksResume)
  Wake->>Apps: Thaw apps, restore zram, swapoff swapfile
```

System services and the lock screen (`niri`, `yami-shell`, `dbus`, `gvfs-daemon`) stay pinned in RAM with `memory.swap.max = 0` so they never block on the suspended volume. Logging out while suspended triggers `mujo-data-drop` (`dmsetup wipe_table data`) so frozen programs fail I/O and exit cleanly.

While locked with the key in RAM, `mujo-sentry` monitors input timing, wrong passwords, and newly plugged input devices, triggering `mujo-data-sleep` if its anomaly score crosses threshold or after 600 s idle.

## Boot hardening

- **Lanzaboote**: `security.mujo.boot.secureBoot = true` replaces GRUB with a signed EFI stub. Keys live on the encrypted data volume (`/persist/userdata/sbctl`, bind-mounted to `/var/lib/sbctl` only while open). `autoGenerateKeys` and `autoEnrollKeys` generate and stage keys after the first unlock; once `/boot/loader/keys/auto/db.auth` exists, the `lzbt` wrapper refuses to install while `data` is locked rather than writing unsigned images.
- **Bootloader lockout**: `boot.loader.systemd-boot.editor = false` disables kernel command-line editing at boot, and `loader.timeout = 0` skips the menu (hold `Space` during boot to pick a generation).
- **Emergency mode**: `systemd.enableEmergencyMode = true` stays enabled with `sulogin` prompting for the root password. `SYSTEMD_SULOGIN_FORCE` is never set.
- **Kernel lockdown**: Off by default. Nixpkgs signs kernel modules, but Lanzaboote builds its EFI stub from bootspec's original kernel without those module certificates; enabling `lockdown=integrity` or `module.sig_enforce=1` without rebuilding the kernel image would block `nvme`, `dm_crypt`, and `btrfs` in the initrd.

## 2a. Enabling Secure Boot in firmware

After the first unlock of a fresh install, `generate-sb-keys.service` and `prepare-sb-auto-enroll.service` (triggered by `mujo-data.target`) create keys in `/var/lib/sbctl`, export `PK.auth`, `KEK.auth`, and `db.auth` to `/boot/loader/keys/auto` (including Microsoft's certificates, which the RX 9060 XT's option ROM needs for display), and re-sign the ESP.

1. Verify the Linux side after unlocking:
   ```bash
   systemctl status generate-sb-keys prepare-sb-auto-enroll
   ```
   Both services should report `active (exited)`.
2. Check that the auto-enroll keys exist and every EFI file is signed:
   ```bash
   ls /boot/loader/keys/auto
   pkexec sbctl verify
   ```
   You should see `PK.auth`, `KEK.auth`, and `db.auth`, and `sbctl verify` should report all EFI binaries signed.
3. Enter UEFI setup (ASUS TUF Z790) and clear existing keys: go to *Boot -> Secure Boot -> Key Management -> Clear Secure Boot Keys*, save, and reboot. `systemd-boot` (`secure-boot-enroll force`) enrolls the `.auth` files automatically and reboots.
4. Enter UEFI setup again, set *OS Type* to *Windows UEFI mode* (enforcing), set a UEFI firmware setup password, and disable booting from external USB media.
5. Confirm enforcement in Linux:
   ```bash
   mujo-secureboot status
   ```
   Expect `Secure Boot State: ENABLED (Enforcing)`.

> [!TIP]
> If the machine fails to boot after enabling enforcement, enter firmware setup and set *OS Type* back to *Other OS* (Secure Boot off). To revert to GRUB, set `security.mujo.boot.secureBoot = false` and rebuild from a working generation or installer chroot.

## 2b. Encrypting the root volume

By default (`encryptRoot = false`), `btrfs_vg/root` is unencrypted, so an attacker with physical access to the SSD can read `/persist/passwd` or modify `/nix/store`. Setting `encryptRoot = true` wraps `btrfs_vg/root` in LUKS2 unlocked in the initrd by TPM 2.0 (PCR 7, bound to your Secure Boot keys).

> [!WARNING]
> Before starting, back up `/persist` to an encrypted external drive and prepare a Fedora or Ubuntu live USB. They boot with Secure Boot on; the NixOS ISO does not.

1. Set `encryptRoot = true` in `nixos/hosts/main/disko.nix` and stage the new boot entry:
   ```bash
   pkexec nixos-rebuild boot --flake /home/user/nixconf#main
   ```
2. Boot the live USB and encrypt `btrfs_vg/root` in place using a long offline recovery passphrase:
   ```bash
   vgchange -ay btrfs_vg
   mount /dev/btrfs_vg/root /mnt && btrfs filesystem resize -64M /mnt && umount /mnt
   cryptsetup reencrypt --encrypt --type luks2 --reduce-device-size 32M /dev/btrfs_vg/root
   cryptsetup open /dev/btrfs_vg/root root
   mount /dev/mapper/root /mnt && btrfs filesystem resize max /mnt && umount /mnt
   ```
3. Boot the new generation using the recovery passphrase.
4. Rotate the login and data password with `passwd` (while `data` is open) so the old hash previously on `/persist/passwd` is invalidated.
5. Seal the root volume to TPM 2.0 PCR 7 and add a recovery key:
   ```bash
   sudo systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7 /dev/btrfs_vg/root
   sudo systemd-cryptenroll --recovery-key /dev/btrfs_vg/root
   ```
6. Reboot (unattended) and run `mujo-inventory`.

> [!NOTE]
> Before step 2, you can roll back by picking the previous generation in the boot menu. After step 2, keep `encryptRoot = true` and repair from the live USB with `cryptsetup open` using your recovery passphrase.

## 2c. Enabling the store tamper check

`mujo-store-sign` and `mujo-store-verify` detect offline modifications to the booted `/nix/store` closure without encrypting the root volume. On every `lzbt install` while `data` is open, `mujo-store-sign` hashes each bootable generation's closure (file types, modes, symlink targets, contents) into `/nix/var/mujo-store/<toplevel>` and signs it with `/var/lib/sbctl/mujo-store.key` (ed25519). When `nixos/security/store-verify/store-verify.pub` exists in the repo, the signed initrd embeds it and writes `ok` or `TAMPERED: ...` to `/run/mujo-store-verify` before anything from disk executes. On mismatch, missing manifest, or invalid signature, boot halts on a `tty1` warning until `Enter` is pressed.

1. Rebuild once with `data` unlocked to generate `/var/lib/sbctl/mujo-store.key`.
2. Export the public key, stage it, and rebuild:
   ```bash
   sudo openssl pkey -in /var/lib/sbctl/mujo-store.key -pubout > nixos/security/store-verify/store-verify.pub
   git add nixos/security/store-verify/store-verify.pub
   ```
3. Prune older generations whose initrds lack the check:
   ```bash
   nh clean all --keep 1
   ```

> [!WARNING]
> If the tamper warning appears at boot, do not enter your password. Shut down and inspect the disk from a live USB; rebuilding in place would sign modified files.

To rotate keys, delete `/nix/var/mujo-store` and `/var/lib/sbctl/mujo-store.key`, then repeat the steps above. Only the booted store closure is verified: `/persist/system`, `persistence.plain`, `/persist/passwd`, and Flatpaks remain readable and writable offline, so this check relies on enforced Secure Boot and a firmware password ([§2a](#2a-enabling-secure-boot-in-firmware)) to prevent initrd replacement.

## Hardware and physical extraction defenses

### DMA protection

`security.mujo.devices.dmaProtection` is `false` by default, and `intel_iommu=off efi=no_disable_early_pci_dma` are appended at order `2000` so no preset can enable them implicitly. Both options act during early device initialization, where they risk a black screen on this Intel/RX 9060 XT combination, and this motherboard does not opt into DMAR platform protection. `services.hardware.bolt.enable = true` remains active for Thunderbolt device authorization.

### USBGuard

USBGuard enforces `presentDevicePolicy = "apply-policy"`, `insertedDevicePolicy = "apply-policy"`, and `implicitPolicyTarget = "block"`. Hubs (`09:*:*`), mass storage (`08:*:*`), and plain HID keyboards/mice (`03:*:*`) are allowed by interface class so input works at the lock screen; specific composite devices are allowlisted by vendor/product ID, descriptor hash, and interface list.

Any other device is blocked and `usbguard-notify` shows a desktop notification with an **Allow** button (and a warning if the device exposes a keyboard interface). IPC access (`Devices=listen,modify`) is granted only to the primary user's UID, never to `guest` (`uid 1001`).

### Removed-SSD exposure

| Target | Observable on removed SSD | Protection status |
| :--- | :--- | :--- |
| ESP (`/boot`) | Signed EFI stubs, kernels, initrds, `.auth` files | Protected (public binaries; `umask=0077`) |
| `/nix` subvolume | Public Nix store packages | Protected (public binaries; verified by [§2c](#2c-enabling-the-store-tamper-check)) |
| `/persist/system`, `userplain`, `passwd` | System state, shell look, `yescrypt` login hash | Unprotected (plain Btrfs; encrypt with [§2b](#2b-encrypting-the-root-volume)) |
| LUKS2 `data` volume | Home, SSH keys, browser/Flatpak data, `/var/lib/sbctl`, swapfile | Protected (LUKS2 with login password; wiped on sleep) |
| `/` and `zram` | Ephemeral runtime state | Protected (RAM only; lost on power-off) |

## Reference

| Component | Purpose | Source |
| :--- | :--- | :--- |
| Data lock & guest flow | `mujo-data-unlock`, `mujo-data.target`, `mujo-guest-wipe`, `passwd` sync | `nixos/security/data-lock/data-lock.nix`, `nixos/desktop/yami/yami-data-unlock.patch` |
| Suspend & key wipe | `mujo-data-sleep`, `mujo-data-wake`, `mujo-data-drop` | `nixos/security/data-lock/data-sleep.nix` |
| Input anomaly daemon | `mujo-sentry` scorer and 600 s idle suspend | `nixos/security/sentry/sentry.nix` |
| Secure Boot & `lzbt` | `security.mujo.boot.secureBoot`, `mujo-secureboot`, bootloader lockout | `nixos/hosts/main/_boot.nix`, `nixos/security/boot.nix` |
| Store tamper check | `mujo-store-sign`, `mujo-store-verify`, offline test `store-verify-check.sh` | `nixos/security/store-verify/store-verify.nix`, `nixos/security/store-verify/store-verify-check.sh` |
| Root LUKS2 option | `encryptRoot` in disko config | `nixos/hosts/main/disko.nix` |
| DMA & USBGuard | `security.mujo.devices.dmaProtection`, USBGuard policy & `usbguard-notify` | `nixos/security/devices.nix`, `nixos/hosts/main/_usbguard.nix` |
