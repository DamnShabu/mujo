# Mujo Security Architecture

Mujo is a declarative NixOS desktop hardened in layers. This document gives the system design, components, and information flow.

---

## 1. System Architecture Overview

```
                         ┌─────────────────────────────┐
                         │       PHYSICAL MACHINE      │
                         │    UEFI 2.7+ with TPM 2.0   │
                         │   Secure Boot (lanzaboote)  │
                         └──────────────┬──────────────┘
                                        │
                                 signed boot
                                        │
                         ┌──────────────▼──────────────┐
                         │          MUJO HOST          │
                         │                             │
                         │  • Ephemeral tmpfs root     │
                         │  • Hardened Linux kernel    │
                         │  • Plain /persist (system)  │
                         └──────────────┬──────────────┘
                                        │
                              lock-screen password
                                        │
                         ┌──────────────▼──────────────┐
                         │      USER DATA (LUKS2)      │
                         │  /persist/userdata, -cache  │
                         │  login keyring unlocked too │
                         └──────────────┬──────────────┘
                                        │
                                XDG Portals / IPC
                                        │
                         ┌──────────────▼──────────────┐
                         │     DESKTOP INTEGRATION     │
                         │   Niri / Wayland, yami      │
                         │    XDG Desktop Portals      │
                         └─────────────────────────────┘
```

---

## 2. Core Subsystems

### 2.1 Boot Chain & Host Integrity
- **Signed boot**: lanzaboote signs every generation with our own keys (`nixos/hosts/main/_boot.nix`); the firmware enforces it once §2a of `docs/physical-security.md` is done.
- **Ephemeral root**: `/` is `tmpfs` (`size=25%`); untracked modifications vanish on reboot.
- **Impermanence**: only explicitly declared paths are bind-mounted from `/persist`.

### 2.2 Storage
- **The system is plain, user data is encrypted.** `persistence.data`/`.cache` live on the LUKS2 volume `btrfs_vg/data`, opened by the lock screen's password (`nixos/security/data-lock.nix`), which also unlocks the login keyring. Details: `docs/storage-model.md`.
- **Guest**: the lock and login screens' "guest" starts a separate account (`guest`, uid 1001, no password, not wheel), whose home is wiped at logout. The owner's data stays closed.

### 2.3 Application Runtimes
There is no sandbox runtime: native applications run with the user's full access. Flatpaks keep their bubblewrap sandbox, narrowed per app in `nixos/apps/flatpak.nix` (no `flatpak-spawn --host`, no keyring, no home where an app does not need it).

### 2.4 Privilege
- `sudo` always asks: `nixos-rebuild` is root-equivalent, so there is no passwordless rule.
- polkit requires admin auth for linger, loop setup, Flatpak system installs and Thunderbolt authorization (`nixos/desktop/desktop.nix`).

### 2.5 Desktop Portals
Standard XDG Desktop Portals (`xdg-desktop-portal-gtk`, `xdg-desktop-portal-gnome`) mediate file picking, screen capture and camera/microphone for Flatpaks.

---

## 3. User Experience

1. **Power On** → signed boot, autologin into a locked session.
2. **Unlock** → one password opens the data volume, the session and the keyring.
3. **Apps** → native and Flatpak windows share Niri workspaces.
4. **Updates** → atomic NixOS generations; a bad one is rolled back from the boot menu.
