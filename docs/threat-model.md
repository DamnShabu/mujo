# Threat Model & Security Invariants

This document defines who mujō defends against, what is explicitly out of scope, and which security invariants the configuration enforces.

## 1. Core Tradeoff

Mujō encrypts user data, not the operating system. The Nix store (`/nix`), system state (`/persist/system`), and `/persist/passwd` remain unencrypted on disk so the machine can boot unattended to a lock screen without a pre-boot passphrase prompt (`nixos/hosts/main/disko.nix`). User data and caches live on a separate LUKS2 volume (`btrfs_vg/data`) that stays closed until the lock screen or a login prompt receives the user's password (`nixos/security/data-lock.nix`).

## 2. Trust Boundaries & Attackers

```mermaid
flowchart TD
    A1["A1: Casual Physical Attacker\n(SSD extraction, USB, evil maid)"]
    A2["A2: Untrusted Native App"]
    A3["A3: Compromised Flatpak / Guest VM"]
    A4["A4: Malicious Update"]
    A5["A5: Kernel / Ring-0 Exploit"]

    subgraph B1["Physical & Boot Boundary"]
        UEFI["UEFI + Secure Boot\n(lanzaboote)"]
        PlainDisk["Plain /nix & /persist/system\n(initrd store-verify)"]
        LuksData["LUKS2 btrfs_vg/data\n(closed until unlock)"]
    end

    subgraph B2["Host & Lock Boundary"]
        Kernel["Hardened Kernel + tmpfs /"]
        Lock["yami Lock Screen + mujo-sentry\n(data-lock / data-sleep)"]
    end

    subgraph B3["Session & Sandbox Boundary"]
        Native["Native User Session\n(full user access)"]
        Flatpak["Flatpak bubblewrap\n(per-app overrides)"]
        VM["QEMU Session VM\n(qemu-jail + passt)"]
    end

    A1 --> UEFI
    A1 --> PlainDisk
    A1 --> LuksData
    A1 --> Lock
    A4 --> Native
    A4 --> Flatpak
    A5 --> Kernel
    A2 --> Native
    A3 --> Flatpak
    A3 --> VM

    UEFI --> PlainDisk
    PlainDisk --> Kernel
    LuksData --> Lock
    Kernel --> Lock
    Lock --> Native
    Native --> Flatpak
    Native --> VM
```

## 3. Adversary Profiles

| Adversary | Capabilities | Defense in mujō |
|---|---|---|
| **A1: Casual Physical Attacker** | Temporary physical access while powered off, sleeping, or locked; can pull the SSD or plug in USB devices. | **User data defended.** `btrfs_vg/data` is LUKS2-encrypted with the login password and closed at boot (`nixos/security/data-lock.nix`). `/` is `tmpfs` (`nixos/hosts/main/disko.nix`). Suspend freezes user apps to `/persist/usercache/swapfile` on the encrypted volume and wipes the volume key with `luksSuspend` (`nixos/security/data-sleep.nix`). While locked with the key in RAM, `mujo-sentry` (`nixos/security/sentry/sentry.py`) wipes the key on anomalous input timing, mouse jigglers, wrong passwords, or new input devices, and suspends after 600 s idle. **System partially defended:** `/nix` and `/persist/system` are plain, so offline writes can alter system binaries. When `nixos/security/store-verify.pub` is present, the signed initrd (`nixos/security/store-verify.nix`) hashes the booted closure and halts on a `tty1` warning if it changed ([docs/physical-security.md](physical-security.md) §2c). `lanzaboote` signs every generation (`nixos/hosts/main/_boot.nix`), which blocks unsigned boot chains once Secure Boot enforcement and a firmware password are set ([docs/physical-security.md](physical-security.md) §2a). |
| **A2: Untrusted Native App** | Arbitrary code running directly in the user session. | **Not defended.** Native applications run with the user's full access to unlocked data, sockets, and the session. |
| **A3: Compromised Flatpak** | Code execution inside a Flatpak sandbox (`nixos/apps/flatpak.nix`). | **Containment.** Flatpaks run in `bubblewrap` with per-app overrides that drop `org.freedesktop.Flatpak` (`flatpak-spawn --host`), `org.freedesktop.secrets` (keyring), and broad home/host filesystem access where not needed. |
| **A3 (VM): Compromised Guest VM** | Malicious code inside a session VM (`nixos/apps/virt.nix`). | **Jail & network isolation.** `qemu-jail` runs QEMU inside `bubblewrap` (user, ipc, net, uts, and cgroup namespaces; `/dev` limited to `/dev/kvm` and the GPU render node; `$HOME` limited to VM directories) with QEMU seccomp. `passt` runs with `--no-map-gw` (blocking host loopback), and SPICE uses a Unix socket without clipboard or file transfer. |
| **A4: Malicious Update / Supply-Chain** | Compromised upstream package or update. | **Not defended at runtime.** An update runs with whatever privileges the application already had. `yami` (which handles the unlock password) is pinned in `flake.nix`; recovery is a generation rollback. |
| **A5: Kernel / Ring-0 Exploitation** | Kernel vulnerability exploited while the session and data volume are unlocked. | **Out of scope.** Commodity hardware cannot isolate Ring 0 from unlocked RAM. Kernel hardening (`nixos/security/kernel.nix`, `nixos/security/mineral.nix`) raises exploitation cost. |

## 4. Security Invariants

**Enforced** means the running configuration maintains the property automatically; **partial** means part of it depends on manual firmware setup.

| Invariant | Status | How it is enforced |
|---|---|---|
| **Storage** (no plaintext user secrets on disk) | Enforced | Home data and caches live on LUKS2 `btrfs_vg/data` (`nixos/hosts/main/disko.nix`). Swap is `zram` plus the encrypted suspend swapfile (`nixos/security/data-sleep.nix`). Core dumps are off (`Storage=none`), and `mujo-inventory` (`nixos/security/storage.nix`) audits `/persist` and `/proc/swaps`. |
| **Offline extraction** | Enforced | Follows from the storage invariant: mounting the SSD elsewhere reveals no user data without the login password. |
| **Boot & store integrity** | Partial | Generations are signed by `lanzaboote` (`nixos/hosts/main/_boot.nix`), and `mujo-store-verify` checks the booted closure in initrd (`nixos/security/store-verify.nix`). Blocking unsigned boot chains requires enabling Secure Boot enforcement and a firmware setup password ([docs/physical-security.md](physical-security.md) §2a). Nothing is sealed to the TPM. |
| **Ephemeral host root** | Enforced | `/` is a RAM-backed `tmpfs` (`size=25%` in `nixos/hosts/main/disko.nix`); unpersisted state vanishes on reboot. |
| **Suspend & memory** | Enforced | `boot.resumeDevice` is asserted empty (`nixos/security/storage.nix`), ruling out hibernation. Suspend freezes user programs to the data swapfile and runs `cryptsetup luksSuspend data` (`nixos/security/data-sleep.nix`). |
| **Guest isolation** | Enforced | "Guest" is a separate account (`guest`, uid 1001, no password, not in `wheel`); the owner's data stays closed, and logout wipes the guest home and reboots (`nixos/security/data-lock.nix`). |

## 5. Explicit Non-Goals & Tradeoffs

- **Unencrypted system volume:** `/nix`, `/persist/system`, and `/persist/passwd` are plain so the machine boots without a pre-boot passphrase. Anyone with offline write access to the SSD can tamper with unverified parts of `/persist/system` (see `encryptRoot` in `nixos/hosts/main/disko.nix` and [docs/physical-security.md](physical-security.md) §2b if you want TPM-backed root encryption).
- **Ring-0 defense while unlocked:** A kernel exploit while the session is open can read unlocked RAM.
- **Native application isolation:** Only Flatpaks and session VMs are sandboxed.
