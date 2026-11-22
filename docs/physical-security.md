# Mujo Physical Security & Verified Boot

This document establishes the physical attack protections, UEFI Secure Boot, TPM measurements, bootloader hardening, and offline extraction defenses for Mujo.

---

## 1. Verified Boot Chain

```
               ┌───────────────────────────────┐
               │         UEFI FIRMWARE         │
               │   Firmware Password Protected │
               │     Secure Boot: Custom PK    │
               └───────────────┬───────────────┘
                               │
                        Signed UKI / EFI
                               │
               ┌───────────────▼───────────────┐
               │    BOOTLOADER / LANZABOOTE    │
               │   Bootloader Editor: Locked   │
               │   Kernel CLI Tamper Protected │
               └───────────────┬───────────────┘
                               │
                        TPM 2.0 PCR Measure
                               │
               ┌───────────────▼───────────────┐
               │    SIGNED KERNEL + INITRD     │
               │   Kernel Lockdown: Integrity  │
               │   SMEP / SMAP / KASLR Active  │
               └───────────────┬───────────────┘
                               │
               ┌───────────────▼───────────────┐
               │       NIXOS ROOT (TMPFS)      │
               │   Persistent Mounts (/persist)│
               └───────────────────────────────┘
```

---

## 2. Boot Hardening & Authentication

1. **Secure Boot & Lanzaboote** — *wired up, currently disabled*:
   - `security.mujo.boot.secureBoot` defaults to `false`, so the host boots via GRUB today. Everything below describes what enabling it buys, not what is presently enforced.
   - Once enabled, NixOS generations are signed by Lanzaboote with user-controlled Secure Boot keys (PK, KEK, db), and unsigned external kernels or modified initrds are rejected by firmware.
   - **While it is off, physical access is root access**: GRUB's menu cannot be locked, so an attacker at the keyboard presses `e`, appends `init=/bin/sh`, and gets a root shell without a password. The storage controls still hold — the vault stays encrypted and swap is random-keyed — but the boot chain itself is not a barrier.

2. **Bootloader Configuration Lockout** — *takes effect with Secure Boot*:
   - Kernel command-line editing at the boot prompt is disabled (`editor = false`). This is a systemd-boot setting, so it does nothing while GRUB is the active loader; GRUB has no equivalent.
   - Timeout is minimized (1 second) to prevent opportunistic modification during unattended boots.

3. **Recovery Authentication**:
   - `systemd.enableEmergencyMode = false`: a failed mount reboots rather than dropping to a shell, so there is no emergency console to authenticate against in the first place.
   - `SYSTEMD_SULOGIN_FORCE` must never be set. It is not an authentication switch — it instructs `systemd-sulogin-shell` to open a root shell *without* prompting, and an earlier revision of `nixos/security/boot.nix` set it while believing the opposite. `tests/security/test-kernel-hardening.sh` fails if it reappears.

4. **Firmware Security Guidelines**:
   - UEFI firmware setup password must be enabled to prevent disabling Secure Boot or altering the boot order.
   - Booting from arbitrary external USB media should be disabled in firmware policy.

---

## 2a. Secure Boot Enrolment Runbook

The host boots through lanzaboote instead of GRUB. GRUB offers no way to lock its menu:
anyone at the keyboard could press `e`, append `init=/bin/sh`, and get root without a
password, which defeats every storage control below it. lanzaboote installs a signed EFI
stub instead, and `boot.loader.systemd-boot.editor = false` removes the command-line prompt.

Everything on the Linux side is in the config (`nixos/hosts/main/_boot.nix`), the same on a
fresh install as on this machine:

- **Keys.** `generate-sb-keys.service` runs `sbctl create-keys` at boot whenever
  `/var/lib/sbctl/keys` does not exist (persisted by `nixos/security/boot.nix`). Until then
  lanzaboote installs unsigned (`allowUnsigned` follows `autoGenerateKeys`), so
  `nixos-install` needs no keys.
- **Enrolment.** `prepare-sb-auto-enroll.service` exports PK/KEK/db as `.auth` files to
  `/boot/loader/keys/auto`, with Microsoft's certificates included (the RX 9060 XT's option ROM
  is Microsoft-signed; without them there is no display), and re-signs everything on the ESP.
  `loader.conf` carries `secure-boot-enroll force`, so systemd-boot enrolls those files by
  itself on the first boot where the firmware is in Setup Mode.

Check the Linux side after the first boot of the new generation:

```bash
systemctl status generate-sb-keys prepare-sb-auto-enroll   # both "active (exited)"
ls /boot/loader/keys/auto                                  # PK.auth KEK.auth db.auth
pkexec sbctl verify                                        # every EFI file signed
```

What is left is firmware-only, and fits in one visit to firmware setup (ASUS TUF Z790): do 1
and 2 together, save, and the next boot enrolls the keys; from the boot after that the
firmware enforces.

1. **Setup Mode.** Boot → Secure Boot → Key Management → *Clear Secure Boot Keys*, save and
   reboot. systemd-boot sees Setup Mode, enrolls the three keys and reboots.
2. **Enforce.** Boot → Secure Boot → OS Type *Windows UEFI mode* (ASUS's name for "enforce");
   set a firmware setup password; disable booting from USB/external media. Secure Boot is
   worth little if an attacker can enter setup and switch it off. Confirm:

   ```bash
   mujo-secureboot status     # expect: Secure Boot State: ENABLED (Enforcing)
   ```
3. **Nothing for the data or the keyring.** Neither is sealed to the TPM: the user data volume
   is LUKS2 with the login password, opened from the lock screen, which unlocks the keyring
   with the same password (`nixos/security/data-lock.nix`). `passwd` changes both, and only
   while the data is open.

**Rollback.** If the machine will not boot after step 2, enter firmware setup, set OS Type to
*Other OS* (Secure Boot off), and boot normally — the signed stub loads fine without
enforcement. The boot menu still lists previous generations, so a bad generation is
recoverable the usual way. To go back to GRUB entirely, set `security.mujo.boot.secureBoot =
false` and rebuild from a working generation or a NixOS installer chroot.

---

## 3. Physical Extraction & "Stolen Drive" Attack Defense

### Attack Scenario
An adversary physically removes the Mujo NVMe/SSD drive and connects it to an external analysis workstation or forensic dock.

### Defense Matrix

| Target Partition / Subvolume | Data Observable to Attacker | Secret Protection Status |
|---|---|---|
| **ESP Partition (`/boot`)** | Public signed kernel, initrd, EFI binaries | **Protected**: No confidential information stored. |
| **Btrfs `/nix` Subvolume** | Public Nix store packages and derivations | **Protected**: Public binaries only. |
| **Btrfs `/persist` Subvolume** | Declarative system configs, non-sensitive state | **Unprotected**: plain btrfs, readable from the removed SSD. Holds no secrets only if `mujo-inventory` is clean; it currently reports the user's `~/.ssh` private key. |
| **Swap Partition** | Ephemeral random-keyed ciphertext | **Protected**: re-keyed at every boot (`randomEncryption` in `nixos/hosts/main/disko.nix`), so pages are unrecoverable after power-off. Hibernation is unavailable as a direct consequence — there is no stable key to resume under. |
| **Root Filesystem (`/`)** | Non-existent (tmpfs in RAM) | **Protected**: Destroyed on power loss. |

---

## 4. "Alternate OS Installation" Attack Defense

### Attack Scenario
An attacker extracts the SSD, replaces or modifies the EFI bootloader or creates a malicious OS partition, and reinstalls the drive.

### Defense Outcome
1. **Secure Boot Enforces Signatures**: Firmware rejects the modified EFI executable.
2. **TPM 2.0 PCR Validation**: Alterations to the partition table or bootloader fail PCR measurements, refusing automatic key release or flagging boot tampering.
3. **User data is encrypted at rest**: `persistence.data`/`.cache` live on a LUKS2 volume that only the lock screen's password opens. What an unauthorized OS can read is the system: the store, flatpaks, `/persist/system`, and `persistence.plain` (the shell's look and the lock screen's wallpaper copy). The unencrypted store is also the weak point left: someone who can write to the SSD can change the programs that later read the password.
