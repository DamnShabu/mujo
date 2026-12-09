# Threat model and security invariants

This document defines who mujō defends against, what is out of scope, and which security invariants the system enforces. It is written for anyone auditing, extending, or operating a mujō machine who needs to know where the trust boundaries sit.

## At a glance

- **Data is encrypted, the OS is not:** User data and caches live on a LUKS2 volume that stays closed until you unlock the session, while the OS boots unattended to a lock screen.
- **Physical attackers are the primary threat:** Cold boots, pulled SSDs, and unattended locked sessions are defended by LUKS2 encryption, a RAM-backed root, suspend key wiping, and input anomaly detection.
- **Sandboxes contain Flatpaks and VMs:** Untrusted Flatpak apps and session VMs run inside isolated namespaces; native desktop apps run with your full user privileges.
- **Firmware enforcement needs manual setup:** Signed boot generations and store hashing are built in, but blocking unsigned boot chains requires enabling Secure Boot and a firmware password in UEFI.

## The core tradeoff

mujō encrypts user data rather than the entire operating system. The Nix store, system state, and account database remain unencrypted on disk so the machine can boot unattended straight to a lock screen without a pre-boot passphrase prompt.

Your personal files and caches live on a separate LUKS2 volume (`btrfs_vg/data`). That volume stays closed at boot until the lock screen or a login prompt receives your password.

## Trust boundaries

```mermaid
flowchart TD
    A1["Casual physical attacker"] --> Boot["UEFI, Secure Boot, and store check"]
    Boot --> Host["Hardened kernel and tmpfs root"]
    Host --> Lock["yami lock screen and sentry"]
    A5["Kernel exploit"] --> Host
    Lock --> Native["Native session (full user access)"]
    Native --> Flatpak["Flatpak sandbox"]
    Native --> VM["Session VM jail"]
    A2["Untrusted native app"] --> Native
    A3["Compromised Flatpak or VM"] --> Flatpak
    A3 --> VM
```

## Adversary profiles

| Adversary | Capabilities | How mujō responds |
|---|---|---|
| **Casual physical attacker** | Temporary physical access while powered off, sleeping, or locked; can pull the SSD or plug in USB devices. | **User data defended.** The data volume is LUKS2-encrypted with your login password and closed at boot. Root is RAM-backed. Suspend freezes user apps to an encrypted swapfile and wipes the volume key from RAM. While locked with the key in RAM, the sentry daemon wipes the key on anomalous input timing, mouse jigglers, wrong passwords, or new input devices, and suspends after 600 s idle. **System partially defended:** offline writes can alter unverified system files, though signed boot generations and initrd store hashing detect Nix store tampering ([physical security](physical-security.md)). |
| **Untrusted native app** | Arbitrary code running directly in your user session. | **Not defended.** Native apps run with full access to unlocked data, sockets, and the session. |
| **Compromised Flatpak** | Code execution inside a Flatpak sandbox. | **Contained.** Flatpaks run in bubblewrap with per-app overrides that drop host spawning, keyring access, and broad filesystem access where not needed. |
| **Compromised guest VM** | Malicious code inside a session VM. | **Jailed and network-isolated.** QEMU runs inside bubblewrap namespaces with seccomp, restricted device and home access, `passt` blocking host loopback, and a local SPICE socket with no clipboard or file transfer. |
| **Malicious update** | Compromised upstream package or supply-chain update. | **Not defended at runtime.** Updates run with the privileges the app already holds. The lock screen (`yami`) is pinned in the flake; recovery is a generation rollback. |
| **Kernel or Ring-0 exploit** | Kernel vulnerability exploited while the session is unlocked. | **Out of scope.** Commodity hardware cannot isolate Ring 0 from unlocked RAM. Kernel hardening raises the cost of exploitation. |

## Security invariants

**Enforced** means the running configuration maintains the property automatically; **partial** means part of it depends on manual firmware setup.

| Invariant | Status | How it is enforced |
|---|---|---|
| **No plaintext user secrets on disk** | Enforced | Home data and caches live on LUKS2 `btrfs_vg/data`. Swap uses zram plus the encrypted suspend swapfile. Core dumps are disabled, and `mujo-inventory` audits `/persist` and `/proc/swaps`. |
| **Offline extraction resistance** | Enforced | Follows from storage encryption: mounting the SSD elsewhere reveals no user data without your login password. |
| **Boot and store integrity** | Partial | Generations are signed by lanzaboote, and `mujo-store-verify` hashes the booted closure in initrd. Blocking unsigned boot chains requires enabling Secure Boot and a firmware password ([physical security](physical-security.md)). Nothing is sealed to the TPM. |
| **Ephemeral host root** | Enforced | `/` is a RAM-backed tmpfs (`size=25%`); unpersisted state vanishes on reboot. |
| **Suspend and memory protection** | Enforced | Hibernation is disabled by assertion (`boot.resumeDevice == ""`). Suspend freezes user programs to the encrypted swapfile and runs `cryptsetup luksSuspend data`. |
| **Guest isolation** | Enforced | Guest is a separate unprivileged account (`guest`, uid 1001, no password, not in `wheel`). Your data stays closed, and guest logout wipes its home and reboots. |

## Explicit non-goals

- **Unencrypted system volume:** `/nix`, `/persist/system`, and `/persist/passwd` stay plain so the machine boots unattended. Anyone with offline write access to the SSD can tamper with unverified parts of `/persist/system`. If you need TPM-backed root encryption, see `encryptRoot` in [physical security](physical-security.md).
- **Ring-0 defense while unlocked:** A kernel exploit while your session is open can read unlocked RAM.
- **Native application isolation:** Only Flatpaks and session VMs are sandboxed.

## Reference

| Component | Source | Details |
|---|---|---|
| Partitioning and LUKS2 layout | `nixos/hosts/main/disko.nix` | `/` tmpfs (`size=25%`), `btrfs_vg/data`, plain `/nix` and `/persist/system`, `encryptRoot` option |
| Unlock and guest session | `nixos/security/data-lock/data-lock.nix` | LUKS2 unlock on login, `guest` (uid 1001) ephemeral home and reboot on logout |
| Suspend key wiping | `nixos/security/data-lock/data-sleep.nix` | Freezes user cgroups to `/persist/usercache/swapfile` and runs `luksSuspend` |
| Input anomaly sentry | `nixos/security/sentry/sentry.py` | Wipes key on anomalous input/auth events; suspends after 600 s idle |
| Signed boot and store check | `nixos/hosts/main/_boot.nix`, `nixos/security/store-verify/store-verify.nix` | lanzaboote signing; initrd closure hash check when `nixos/security/store-verify/store-verify.pub` exists |
| Storage and coredump audit | `nixos/security/storage.nix` | `Storage=none`, `boot.resumeDevice == ""` assertion, `mujo-inventory` |
| Kernel hardening | `nixos/security/kernel.nix`, `nixos/security/mineral.nix` | Allocator flags, sysctls, and `nix-mineral` compatibility preset |
| Flatpak and VM sandboxes | `nixos/apps/flatpak/flatpak.nix`, `nixos/apps/virt.nix` | Per-app bubblewrap overrides; `qemu-jail` with `passt --no-map-gw` and Unix SPICE |
| Lock screen pin | `flake.nix` | Pins `yami`, which handles the unlock password |
