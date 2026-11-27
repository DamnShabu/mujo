# Mujo Threat Model & Security Invariants

This document establishes the adversary profiles, security boundaries, invariants, and non-goals of Mujo.

---

## 1. Adversary Profiles

| Adversary Level | Capabilities | Expected Defense |
|---|---|---|
| **A1: Casual Physical Attacker** | Temporary physical access while powered off or locked (theft, evil maid). Can extract the SSD or boot USB media. | **Data: defended.** User data is LUKS2 with the login password and closed until the lock screen opens it; swap is `zram` (RAM) plus `/persist/usercache/swapfile` on the data volume while open (`nixos/security/data-sleep.nix` freezes user programs there and wipes the volume key with `luksSuspend` on sleep); `/` is tmpfs. While locked with the key in RAM, `mujo-sentry` (`nixos/security/sentry/sentry.nix`) wipes the key on anomalous input, a new input device plugged in, or 3 wrong passwords and suspends after 600 s idle. **System: not defended** — the store and `/persist/system` are plain, so someone who can *write* to the SSD can change the programs that later read the password (and `/persist/passwd` is readable offline). With `store-verify.pub` set (`docs/physical-security.md` §2c), a change to the booted store closure is caught by the signed initrd before anything from the disk runs; the rest of the plain disk is not covered. **Boot chain:** lanzaboote signs every generation, but it is only a barrier once the firmware enforces and has a setup password (`docs/physical-security.md` §2a). |
| **A2: Malicious / Untrusted Application** | Malicious or compromised third-party code. | **Not defended for native apps**: they run with the user's full access. Flatpaks run in bubblewrap with per-app overrides (`nixos/apps/flatpak.nix`). |
| **A3: Compromised Sandboxed App** | Flatpak compromised inside its sandbox. | **Flatpak containment**: namespaces and the app's filesystem allowlist; `org.freedesktop.Flatpak` and `org.freedesktop.secrets` are denied where the manifest asked for them. Raw keyboard input is not reachable: the user is not in `input` and OpenRGB's rules no longer grant `uaccess` on input nodes. |
| **A3 (VM): Compromised Guest VM** | Malicious code inside a session VM (`nixos/apps/virt.nix`). | **QEMU jail & network isolation**: `qemu-jail` wraps QEMU in `bubblewrap` (user/ipc/net/uts/cgroup namespaces, no network, `/dev` restricted to `/dev/kvm` and the render node, `$HOME` restricted to VM dirs) with QEMU seccomp; `passt` runs with `--no-map-gw` (blocks host loopback) and SPICE uses a Unix socket without clipboard or file transfer. |
| **A4: Malicious Supply-Chain / Update** | Malicious payload in an update. | **Not defended**: an update runs wherever the application ran before. yami (which handles the password) is pinned to a reviewed rev in `flake.nix`. Recovery is a generation rollback. |
| **A5: Kernel / Ring-0 Exploitation** | Host kernel compromise while the session and keyring are unlocked. | **Non-goal**: commodity hardware cannot keep Ring 0 from unlocked RAM. Mitigations (KASLR, SMAP, SMEP, BPF restrictions, kexec disabled) raise the cost. |

---

## 2. Security Invariants

**Enforced** means the running host holds the property; **partial** means part of it is manual or out of scope, as stated.

1. **Storage Invariant (no plaintext secrets on persistent media)** — *enforced for user data*:
   The home (keys, tokens, browser data, documents) lives on the LUKS2 data volume. Swap is `zram` (RAM) and `/persist/usercache/swapfile` on that LUKS2 volume while open (`nixos/security/data-sleep.nix`); crash dumps are off. What remains plain is `/persist/system`, `persistence.plain`, and `/persist/passwd`; `mujo-inventory` reports secrets found in `/persist/system` (and checks active swap and core dumps).

2. **Offline Extraction Invariant** — *enforced, follows from 1*:
   Mounting the removed SSD elsewhere reveals no user data without the login password.

3. **Boot Integrity Invariant** — *partial*:
   Generations are signed (`security.mujo.boot.secureBoot = true`). Rejection of unsigned chains depends on firmware enforcement and a firmware password, a manual step (`docs/physical-security.md` §2a). With `store-verify.pub` set, the signed initrd verifies the booted store closure against its signed manifest (`nixos/security/store-verify.nix`). Nothing is sealed to the TPM.

4. **Ephemeral Host Root Invariant** — *enforced*:
   `/` is a RAM-backed `tmpfs`; unpersisted state is destroyed on every reboot.

5. **Crash Dump & Memory Invariant** — *enforced*:
   Core dumps are not stored (`Storage=none`); hibernation is impossible, and suspend freezes user programs to the data swapfile and wipes the data key (`nixos/security/data-sleep.nix`).

6. **Guest Isolation Invariant** — *enforced*:
   "Guest" is a separate account (uid 1001, no password, not wheel); the owner's data stays closed and the guest's home is wiped and the machine rebooted at logout.

---

## 3. Trust Boundaries & Information Flow

```
                           ┌───────────────────────────┐
                           │      PHYSICAL BOUNDARY    │
                           │  UEFI + Secure Boot + SSD │
                           └─────────────┬─────────────┘
                                         ▼
                           ┌───────────────────────────┐
                           │     HOST HARDENING        │
                           │  Kernel / PAM / polkit    │
                           └─────────────┬─────────────┘
                                         ▼
                           ┌───────────────────────────┐
                           │  LOCK SCREEN (password)   │
                           │  opens LUKS2 user data    │
                           └─────────────┬─────────────┘
                                         ▼
                           ┌───────────────────────────┐
                           │   DESKTOP (Niri / yami)   │
                           │  native apps, Flatpaks    │
                           └───────────────────────────┘
```

---

## 4. Explicit Non-Goals & Tradeoffs

- **The system is not encrypted.** Only user data is; the store and system state are plain so the machine boots to a lock screen without a passphrase prompt. The cost is A1 write access to the system (see above).
- **Hardware-enforced Ring-0 defense**: an active kernel exploit while the keyring is unlocked cannot be prevented from reading memory.
