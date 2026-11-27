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

- **Keys.** Keys live on the encrypted data volume (`/persist/userdata/sbctl`), bind-mounted to
  `/var/lib/sbctl` only while the data is open (`nixos/security/data-lock.nix`).
  `generate-sb-keys.service` and `prepare-sb-auto-enroll.service` run from `mujo-data.target`
  once unlocked (at boot, with the data still locked, they are skipped). Until keys exist,
  lanzaboote installs unsigned (`allowUnsigned` follows `autoGenerateKeys`), so
  `nixos-install` needs no keys; once `/boot/loader/keys/auto/db.auth` exists, `lzbt install`
  refuses to rebuild while the data is locked rather than writing unsigned images.
- **Enrolment.** `prepare-sb-auto-enroll.service` exports PK/KEK/db as `.auth` files to
  `/boot/loader/keys/auto`, with Microsoft's certificates included (the RX 9060 XT's option ROM
  is Microsoft-signed; without them there is no display), and re-signs everything on the ESP.
  `loader.conf` carries `secure-boot-enroll force`, so systemd-boot enrolls those files by
  itself on the first boot where the firmware is in Setup Mode.

Check the Linux side after the first unlock of the new generation:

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
`pam_unix`), `/persist/passwd` (a hash of the data volume's password) and `persistence.plain`
(niri and foot config that runs at login). Anyone with the SSD for a few minutes can patch the
store to capture the password at the next unlock, or take `/persist/passwd` offline to crack
it. Encrypting the root closes all of that.

The design keeps today's boot: the TPM opens the root in the initrd with no prompt, but only
for a boot chain verified by our Secure Boot keys (PCR 7). The data volume keeps its own
password. The switch is `encryptRoot` in `nixos/hosts/main/disko.nix`.

**Before you start.** Back up `/persist` (it holds Mullvad, flatpaks and the system state) to
an encrypted external drive. Have a Fedora or Ubuntu live USB: they boot with Secure Boot on,
because Microsoft's keys stay enrolled. The NixOS ISO does not.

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
   - **The login/data password**, with `passwd` while the data is open: the old hash sat on
     plain disk (`/persist/passwd`). (The Secure Boot keys in `/var/lib/sbctl` are already on
     the encrypted data volume.)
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

## 2c. Store Tamper Check

The alternative to §2b that keeps the root unencrypted (`nixos/security/store-verify.nix`).
It detects an offline change to the system; it does not stop anyone reading the disk.

**How it works.** Every bootloader install (rebuild), with the data open, hashes each
bootable generation's closure per store path (file types, modes, symlink targets, contents)
into `/nix/var/mujo-store/<toplevel>` and signs it with an ed25519 key at
`/var/lib/sbctl/mujo-store.key`, on the encrypted data volume. The signed initrd carries the
public key (`nixos/security/store-verify.pub`) and, before anything from the disk runs,
re-hashes the closure (about 11 GB, a few seconds). Any mismatch, missing manifest or bad
signature stops the boot on a full-screen warning on tty1 that lists the changed store paths;
Enter boots anyway. The result is in `/run/mujo-store-verify` (`ok` or `TAMPERED: ...`).
The warning must come from the initrd: anything later runs from the disk being checked.

**Enable.**

1. Rebuild once (data unlocked). It creates the signing key and prints its path.
2. `sudo openssl pkey -in /var/lib/sbctl/mujo-store.key -pubout > nixos/security/store-verify.pub`,
   `git add` it, rebuild again. From then on every boot is checked.
3. Remove the generations from before step 2 (`nh clean all --keep 1`): their initrds have no
   check, and the loader's default entry (on the plain ESP) can point at one.

**If the warning appears.** Do not type the password at the lock screen. Shut down and look at
the disk from a live USB; repairing in place and rebuilding would sign whatever is now on it.
To rotate the key, delete `/nix/var/mujo-store` and `mujo-store.key`, then repeat the steps above.

**What it does not cover.** Only the booted closure is checked. Outside it stay writable
offline: `/persist/system` state, `persistence.plain`, the flatpaks (they run after the
unlock, with the data open) and anything run from outside the closure. The disk stays
readable, including `/persist/passwd`, an offline-crackable hash of the data password. It all
rests on Secure Boot being enforced with a firmware password (§2a); without that, the initrd
can be replaced together with the store. Self-check: `bash nixos/security/store-verify-check.sh`.

---

## 3. Physical Extraction & "Stolen Drive" Attack Defense

### Attack Scenario
An adversary physically removes the Mujo NVMe/SSD drive and connects it to an external analysis workstation or forensic dock.

### Defense Matrix

| Target Partition / Subvolume | Data Observable to Attacker | Secret Protection Status |
|---|---|---|
| **ESP Partition (`/boot`)** | Public signed kernel, initrd, EFI binaries | **Protected**: No confidential information stored. |
| **Btrfs `/nix` Subvolume** | Public Nix store packages and derivations | **Protected**: Public binaries only. |
| **Btrfs `/persist` Subvolume** | System state (`/persist/system`), `persistence.plain`, and `/persist/passwd` | **Unprotected**: plain btrfs, readable from the removed SSD. Holds no secrets as long as `mujo-inventory` is clean (`/persist/passwd` holds the yescrypt login hash). |
| **LUKS2 `data` Volume** | Home: `persistence.data`, `persistence.cache`, `/var/lib/sbctl` (signing keys), and suspend swapfile | **Protected**: LUKS2 with the login password, never opened at boot (`nixos/security/data-lock.nix`); key wiped on suspend (`nixos/security/data-sleep.nix`). |
| **Swap** | 16 GB partition unused; active swap is zram (RAM) plus `/persist/usercache/swapfile` on `data` during suspend | **Protected**: zram is lost on power-off; the suspend swapfile lives on LUKS2 `data` whose key is wiped on sleep (`nixos/security/data-sleep.nix`). Hibernation is unsupported. |
| **Root Filesystem (`/`)** | Non-existent (tmpfs in RAM) | **Protected**: Destroyed on power loss. |

While the screen is locked with the data key still in RAM, `mujo-sentry` (`nixos/security/sentry/sentry.nix`) scores suspicious input (typing timing, mouse jigglers, wrong passwords, new input devices) and wipes the key (`mujo-data-sleep.service`) at the threshold, or suspends the machine after 10 minutes idle (`IDLE = 600`), leaving only the lock screen waiting for the password.

---

## 4. "Alternate OS Installation" Attack Defense

### Attack Scenario
An attacker extracts the SSD, replaces or modifies the EFI bootloader or creates a malicious OS partition, and reinstalls the drive.

### Defense Outcome
1. **Secure Boot Enforces Signatures**: Firmware rejects the modified EFI executable.
2. **TPM 2.0 PCR Validation**: Alterations to the partition table or bootloader fail PCR measurements, refusing automatic key release or flagging boot tampering.
3. **User data is encrypted at rest**: `persistence.data`/`.cache` live on a LUKS2 volume that only the lock screen's password opens. What an unauthorized OS can read is the system: the store, flatpaks, `/persist/system`, `/persist/passwd`, and `persistence.plain` (the shell's look and the lock screen's wallpaper copy). The unencrypted store is also the weak point left: someone who can write to the SSD can change the programs that later read the password — caught at boot when `nixos/security/store-verify.pub` is set (§2c), while the rest of the plain disk stays uncovered.
