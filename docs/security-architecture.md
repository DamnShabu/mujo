# Mujo Security Architecture

Mujo turns a declarative NixOS desktop into a multi-layered security architecture with cooperating subsystems. This document details the system design, components, and information flow.

---

## 1. System Architecture Overview

```
                         ┌─────────────────────────────┐
                         │       PHYSICAL MACHINE      │
                         │    UEFI 2.7+ with TPM 2.0   │
                         │     Secure Boot Enabled     │
                         └──────────────┬──────────────┘
                                        │
                                 verified boot
                                        │
                         ┌──────────────▼──────────────┐
                         │          MUJO HOST          │
                         │                             │
                         │  • Ephemeral tmpfs root     │
                         │  • Hardened Linux Kernel    │
                         │  • Strict Systemd Sandboxes │
                         │  • Hardened Stateful F/W    │
                         └──────────────┬──────────────┘
                                        │
                         ┌──────────────▼──────────────┐
                         │      PERSISTENT STATE       │
                         │         (/persist)          │
                         │                             │
                         │  • Impermanence             │
                         │  • Explicit allow-list      │
                         │  • Plaintext audit          │
                         └──────────────┬──────────────┘
                                        │
                                XDG Portals / IPC
                                        │
                         ┌──────────────▼──────────────┐
                         │     DESKTOP INTEGRATION     │
                         │        Niri / Wayland       │
                         │    XDG Desktop Portals      │
                         └─────────────────────────────┘
```

---

## 2. Core Subsystems

### 2.1 Boot Chain & Host Integrity
- **Verified Boot**: Bootloader entries and kernel artifacts are verified via Secure Boot.
- **TPM Measurements**: PCR measurements ensure tamper detection during boot.
- **Ephemeral Host Root**: Root filesystem is mounted on `tmpfs` (`size=25%`). System files and state vanish on reboot, wiping untracked modifications.
- **Impermanence**: Only explicitly declared paths are persisted to `/persist` via bind mounts.

### 2.2 Storage
- **Persistent state is unencrypted at rest.** Only `/persist` survives a reboot, and it is a plain btrfs subvolume; swap is the only encrypted volume (re-keyed every boot). There is no encrypted container: an earlier LUKS2 vault and the credential broker that read from it were removed as unused.
- **Secrets therefore belong in the login keyring** (gnome-keyring, unlocked by the login password), not in plaintext files. `mujo-inventory` (Settings → Security → Plaintext Storage Audit) reports private keys, tokens and credentials it finds on `/persist`.

### 2.3 Application Runtimes
There is no sandbox runtime: every application runs on the host with the user's full access. Flatpaks keep their own bubblewrap sandbox, narrowed per app in `nixos/apps/flatpak.nix`.

### 2.4 Desktop Portals
- Mediates system requests (file picking, notifications, camera/microphone, clipboard) between Flatpak applications and the host compositor (Niri).
- Employs standard XDG Desktop Portals (`xdg-desktop-portal-gtk`, `xdg-desktop-portal-gnome`).
- Mediates camera/mic hardware through portal permission prompts rather than raw `/dev/video*` binding.

---

## 3. User Experience (Zero Overhead UX)

To the user, security mechanisms are transparent:
1. **Power On** → System boots securely.
2. **Login** → Single password unlocks the user session and the login keyring.
3. **Application Launch** → Native and Flatpak windows integrate seamlessly into Niri workspaces.
4. **Updates** → Atomic NixOS generations; a bad one is rolled back from the boot menu.
