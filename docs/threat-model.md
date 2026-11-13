# Mujo Threat Model & Security Invariants

This document establishes the adversary profiles, security boundaries, fundamental invariants, and non-goals of the Mujo operating system.

---

## 1. Adversary Profiles

| Adversary Level | Capabilities | Expected Defense |
|---|---|---|
| **A1: Casual Physical Attacker** | Temporary physical access to the device while powered off or locked (e.g., opportunistic theft, evil maid in hotel room). Can extract SSD or boot USB media. | **Weak today.** Swap is encrypted and the root is wiped every boot, but `/persist` is unencrypted, so anything persisted (§2 invariants 1 and 2) is readable from the removed SSD; only what sits in the login keyring is encrypted. The *boot chain* is not defended either: this host boots GRUB, `security.mujo.boot.secureBoot` is `false`, and GRUB's editor gives anyone at the keyboard `init=/bin/sh`. Full defense requires walking `docs/physical-security.md` §2a. |
| **A2: Malicious / Untrusted Application** | Running malicious or compromised third-party application code (e.g., malware from web, compromised dependency). | **Not defended for native apps**: there is no sandbox runtime, so a native application runs on the host with the user's full access. Flatpaks run in their own bubblewrap sandbox with per-app overrides (`nixos/apps/flatpak.nix`). |
| **A3: Compromised Sandboxed App** | Flatpak application compromised inside its sandbox. | **Flatpak containment**: bubblewrap namespaces and the app's filesystem allowlist. Whatever an override grants (e.g. Steam's `org.freedesktop.Flatpak` talk-name, a full escape) is reachable. |
| **A4: Malicious Supply-Chain / Update** | Malicious payload introduced in application update. | **Not defended**: an update runs wherever the application ran before. Recovery is a NixOS generation rollback. |
| **A5: Kernel / Ring-0 Exploitation** | Complete host kernel compromise while the session (and its unlocked keyring) is live. | **Non-Goal / Boundary**: Physical and memory isolation on commodity hardware cannot prevent full Ring 0 from accessing unlocked RAM keys. Mitigations (KASLR, SMAP, SMEP, Lockdown, BPF lockdown) maximize exploitation difficulty, and secrets exist in RAM for the absolute minimal window. |

---

## 2. Fundamental Security Invariants

Each invariant below is marked with what the shipped configuration actually
enforces. **Enforced** means the running host holds the property with no switch
to throw; **conditional** means the mechanism is built, wired and documented but
sits behind a default-off switch, because turning it on either replaces the
bootloader or changes every application launch at once. A conditional invariant
is a design commitment, not a property you may currently rely on.

1. **Storage Invariant (No Plaintext Secrets on Persistent Media)** — *not enforced*:
   Sensitive plaintext (SSH keys, GPG keys, tokens, browser passwords, private documents) must not reside on unencrypted persistent storage (`/persist`, swap, or crash dumps). Swap and crash dumps hold; `/persist` does not, since the LUKS2 vault was removed. Secrets belong in the login keyring, and `mujo-inventory` reports what it finds outside it.

2. **Offline Extraction Invariant** — *not enforced* (follows from 1):
   Removing the physical storage drive and mounting it on an external system must reveal **zero** plaintext credentials, personal tokens, or private document contents.

3. **Boot Integrity Invariant** — *conditional on `security.mujo.boot.secureBoot`, which is `false` on this host*:
   Any modification to the boot chain (UEFI firmware, bootloader, kernel, initrd) must be detected prior to execution via UEFI Secure Boot and TPM measurements, preventing bootloader hijacking or unauthorized OS substitution.

4. **Ephemeral Host Root Invariant** — *enforced*:
   The root filesystem `/` is a RAM-backed `tmpfs`. Unpersisted system state, temporary files, and runtime residues are destroyed on every reboot.

5. **Quarantine Invariant** — *retired* with the MicroVM quarantine domain.

6. **Graduation Invariant** — *retired* with the trust engine.

7. **Atomic Rollback Invariant** — *retired* with the trust engine; system-wide rollback is a NixOS generation.

8. **Crash Dump & Memory Invariant** — *enforced*:
   Process memory dumps and core dumps for sensitive processes are disabled or restricted to prevent RAM secrets from landing in disk caches.

---

## 3. Trust Boundaries & Information Flow

```
                           ┌───────────────────────────┐
                           │      PHYSICAL BOUNDARY    │
                           │  UEFI + TPM 2.0 + Storage │
                           └─────────────┬─────────────┘
                                         │
                                         ▼
                           ┌───────────────────────────┐
                           │     HOST HARDENING        │
                           │  Kernel / Namespaces / PAM│
                           └─────────────┬─────────────┘
                                         │
                           ┌─────────────▼─────────────┐
                           │     PERSISTENT STATE      │
                           │  (/persist) Impermanence  │
                           │  allowlist; secret audit  │
                           └─────────────┬─────────────┘
                                         ▼
                           ┌───────────────────────────┐
                           │   MUJO DESKTOP INTEGRATION│
                           │       Niri / Wayland      │
                           └───────────────────────────┘
```

---

## 4. Explicit Non-Goals & Architectural Tradeoffs

- **No Full-Disk Encryption**: FDE requires repartitioning the disk, and the file-backed LUKS2 vault that stood in for it was removed as unused. What remains is a wiped root, encrypted/ephemeral swap, the login keyring and — once invariant 3 is switched on — Secure Boot. The accepted tradeoff is that everything persisted outside the keyring is readable from the removed SSD.
- **Hardware-Enforced Ring-0 Defense**: On commodity x86_64 hardware, an active kernel exploit while the keyring is unlocked in RAM cannot be prevented from inspecting physical memory. The goal is compromise containment before kernel-level escalation occurs.
