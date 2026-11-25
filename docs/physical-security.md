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
               │   Kernel Lockdown: none (*)   │
               │   SMEP / SMAP / KASLR Active  │
               └───────────────┬───────────────┘
                               │
               ┌───────────────▼───────────────┐
               │       NIXOS ROOT (TMPFS)      │
               │   Persistent Mounts (/persist)│
               └───────────────────────────────┘
```

(*) Lockdown is off. Every module fails signature verification (the kernel
is tainted `E`): nixpkgs signs modules but leaves their certificates out of
the kernel unless `rebuildImage` is opted into, and lanzaboote builds its
image from bootspec's original kernel. `lockdown=integrity` or
`module.sig_enforce=1` would refuse nvme, dm_crypt and btrfs in the initrd:
no boot. The path: certificates into lanzaboote's image, proven in
`tests/vm/` with `/proc/sys/kernel/tainted` = 0; then `module.sig_enforce=1`;
then `lockdown=integrity`, each in its own generation.

---

## 2. Boot Hardening & Authentication

1. **Secure Boot & Lanzaboote** — *on* (`security.mujo.boot.secureBoot = true` in `nixos/hosts/main/_boot.nix`):
   - Every generation is signed by lanzaboote with our own keys (PK, KEK, db). Whether the firmware *rejects* unsigned chains is the manual step in §2a.
   - Until the firmware enforces and has a setup password, physical access can switch Secure Boot off. The data volume stays encrypted either way.

2. **Bootloader Configuration Lockout**:
   - Kernel command-line editing at the boot prompt is disabled (`boot.loader.systemd-boot.editor = false`), so nobody at the keyboard can append `init=/bin/sh`.
   - No menu by default (`loader.timeout = 0`); hold Space during boot to pick another generation.

3. **Recovery Authentication**:
   - Emergency mode stays enabled (`systemd.enableEmergencyMode = true`), and its console asks for the root password via `sulogin`.
   - `SYSTEMD_SULOGIN_FORCE` must never be set. It is not an authentication switch — it instructs `systemd-sulogin-shell` to open a root shell *without* prompting, and an earlier revision of `nixos/security/boot.nix` set it while believing the opposite. `tests/security/test-kernel-hardening.sh` fails if it reappears.

4. **Firmware Security Guidelines**:
   - UEFI firmware setup password must be enabled to prevent disabling Secure Boot or altering the boot order.
   - Booting from arbitrary external USB media should be disabled in firmware policy.

---

## 2a. Secure Boot Enrolment Runbook

The host boots through lanzaboote instead of GRUB. GRUB offers no way to lock its menu:
anyone at the keyboard could press `e`, append `init=/bin/sh`, and get root without a
password. lanzaboote installs a signed EFI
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

## 2b. Root Volume Encryption Runbook

Secure Boot checks only the stub, kernel and initrd. Everything after that comes from
`btrfs_vg/root`, which is unencrypted: `/nix/store` (the lock screen, the unlock script,
`pam_unix`), `/var/lib/sbctl` (the Secure Boot signing keys), `/persist/passwd` (a hash of
the data volume's password) and `persistence.plain` (niri and foot config that runs at
login). Anyone with the SSD for a few minutes can read the signing keys, or patch the store
to capture the password at the next unlock. Encrypting the root closes all of that.

The design keeps today's boot: the TPM opens the root in the initrd with no prompt, but only
for a boot chain verified by our Secure Boot keys (PCR 7). The data volume keeps its own
password. The switch is `encryptRoot` in `nixos/hosts/main/disko.nix`.

**Before you start.** Back up `/persist` (it holds the Secure Boot keys, Mullvad, flatpaks and
the system state) to an encrypted external drive. Have a Fedora or Ubuntu live USB: they boot
with Secure Boot on, because Microsoft's keys stay enrolled. The NixOS ISO does not.

1. **Prepare the generation, but don't use it yet.** Set `encryptRoot = true`, then
   `pkexec nixos-rebuild boot --flake /home/user/nixconf#main`. The current generation stays
   in the boot menu (hold Space at boot), and it still boots as long as step 2 hasn't run.
2. **Encrypt in place, from the live USB.** This can be resumed if interrupted, but not undone:
   ```bash
   vgchange -ay btrfs_vg
   mount /dev/btrfs_vg/root /mnt && btrfs filesystem resize -64M /mnt && umount /mnt
   cryptsetup reencrypt --encrypt --type luks2 --reduce-device-size 32M /dev/btrfs_vg/root
   #   the passphrase it asks for is the recovery passphrase: long, random, written down offline
   cryptsetup open /dev/btrfs_vg/root root
   mount /dev/mapper/root /mnt && btrfs filesystem resize max /mnt && umount /mnt
   ```
3. **Boot the new generation.** It asks for the recovery passphrase (the TPM has no key yet).
4. **Rotate what was readable until now**, before sealing anything to PCR 7:
   - **The Secure Boot keys.** Move `/var/lib/sbctl` aside, put the firmware in Setup Mode,
     rebuild (`autoGenerateKeys` makes new keys), reboot (`autoEnrollKeys` enrolls them), then
     re-enable enforcement (§2a).
   - **The login/data password**, with `passwd` while the data is open: the old hash sat on
     plain disk.
5. **Seal the root to the TPM:**
   ```bash
   sudo systemd-cryptenroll --tpm2-device=auto --tpm2-pcrs=7 /dev/btrfs_vg/root
   sudo systemd-cryptenroll --recovery-key /dev/btrfs_vg/root   # keep it offline too
   ```
   Add `--tpm2-with-pin=yes` to also require a PIN at boot. That protects against TPM
   sniffing and fault attacks, at the cost of a boot prompt.
6. Reboot. There should be no prompt. Then `mujo-inventory`: the system side is now ciphertext.

**What stays true.** Any generation signed by our keys unlocks the root, so a firmware setup
password and enforced Secure Boot (§2a) are what hold this up. Re-enrolling Secure Boot keys
or a firmware update that changes the db changes PCR 7. The next boot then asks for the
recovery passphrase; run step 5 again. In-place encryption doesn't erase the old plaintext
blocks the SSD keeps in reserve: the rotation in step 4 is what makes them worthless.

**Rollback.** Before step 2, pick the previous generation in the boot menu. After step 2,
the previous generations can't mount the root: keep `encryptRoot = true`, and repair from the
live USB (`cryptsetup open` with the recovery passphrase).

---

## 3. Physical Extraction & "Stolen Drive" Attack Defense

### Attack Scenario
An adversary physically removes the Mujo NVMe/SSD drive and connects it to an external analysis workstation or forensic dock.

### Defense Matrix

| Target Partition / Subvolume | Data Observable to Attacker | Secret Protection Status |
|---|---|---|
| **ESP Partition (`/boot`)** | Public signed kernel, initrd, EFI binaries | **Protected**: No confidential information stored. |
| **Btrfs `/nix` Subvolume** | Public Nix store packages and derivations | **Protected**: Public binaries only. |
| **Btrfs `/persist` Subvolume** | System state (`/persist/system`) and `persistence.plain` | **Unprotected**: plain btrfs, readable from the removed SSD. Holds no secrets as long as `mujo-inventory` is clean. |
| **LUKS2 `data` Volume** | Home: `persistence.data`, `persistence.cache` | **Protected**: LUKS2 with the login password, never opened at boot (`nixos/security/data-lock.nix`). |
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
