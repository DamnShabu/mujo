# Mujo Threat Model & Security Invariants

This document establishes the adversary profiles, security boundaries, invariants, and non-goals of Mujo.

---

## 1. Adversary Profiles

| Adversary Level | Capabilities | Expected Defense |
|---|---|---|
| **A1: Casual Physical Attacker** | Temporary physical access while powered off or locked (theft, evil maid). Can extract the SSD or boot USB media. | **Data: defended.** User data is LUKS2 with the login password and closed until the lock screen opens it; swap is random-keyed; `/` is tmpfs. **System: not defended** — the store and `/persist/system` are plain, so someone who can *write* to the SSD can change the programs that later read the password. **Boot chain:** lanzaboote signs every generation, but it is only a barrier once the firmware enforces and has a setup password (`docs/physical-security.md` §2a). |
| **A2: Malicious / Untrusted Application** | Malicious or compromised third-party code. | **Not defended for native apps**: they run with the user's full access. Flatpaks run in bubblewrap with per-app overrides (`nixos/apps/flatpak.nix`). |
| **A3: Compromised Sandboxed App** | Flatpak compromised inside its sandbox. | **Flatpak containment**: namespaces and the app's filesystem allowlist; `org.freedesktop.Flatpak` and `org.freedesktop.secrets` are denied where the manifest asked for them. Raw keyboard input is not reachable: the user is not in `input` and OpenRGB's rules no longer grant `uaccess` on input nodes. |
| **A4: Malicious Supply-Chain / Update** | Malicious payload in an update. | **Not defended**: an update runs wherever the application ran before. yami (which handles the password) is pinned to a reviewed rev in `flake.nix`. Recovery is a generation rollback. |
| **A5: Kernel / Ring-0 Exploitation** | Host kernel compromise while the session and keyring are unlocked. | **Non-goal**: commodity hardware cannot keep Ring 0 from unlocked RAM. Mitigations (KASLR, SMAP, SMEP, lockdown, BPF restrictions) raise the cost. |

---

## 2. Security Invariants

**Enforced** means the running host holds the property; **partial** means part of it is manual or out of scope, as stated.

1. **Storage Invariant (no plaintext secrets on persistent media)** — *enforced for user data*:
   The home (keys, tokens, browser data, documents) lives on the LUKS2 data volume. Swap is random-keyed, crash dumps are off. What remains plain is `/persist/system` and `persistence.plain`; `mujo-inventory` reports secrets found there.

2. **Offline Extraction Invariant** — *enforced, follows from 1*:
   Mounting the removed SSD elsewhere reveals no user data without the login password.

3. **Boot Integrity Invariant** — *partial*:
   Generations are signed (`security.mujo.boot.secureBoot = true`). Rejection of unsigned chains depends on firmware enforcement and a firmware password, a manual step (`docs/physical-security.md` §2a). Nothing is sealed to the TPM.

4. **Ephemeral Host Root Invariant** — *enforced*:
   `/` is a RAM-backed `tmpfs`; unpersisted state is destroyed on every reboot.

5. **Crash Dump & Memory Invariant** — *enforced*:
   Core dumps are not stored (`Storage=none`); hibernation is impossible.

6. **Guest Isolation Invariant** — *enforced*:
   "Guest" is a separate account (uid 1001, no password, not wheel); the owner's data stays closed and the guest's home is wiped at logout.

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
