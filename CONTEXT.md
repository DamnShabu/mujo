# mujō Domain Glossary

mujō is a personal, impermanent, hardened NixOS desktop running the yami shell on Niri, with user data on a LUKS2 volume opened at the lock screen.

| Term | Definition |
| :--- | :--- |
| **data volume** | The LUKS2-encrypted LVM logical volume `btrfs_vg/data` (`nixos/hosts/main/disko.nix`) holding `/persist/userdata` and `/persist/usercache`. Boot never opens it; `mujo-data-unlock` opens it when you unlock at the yami lock screen (`nixos/security/data-lock.nix`). |
| **plain persistence** | Unencrypted user state under `/persist/userplain` (`persistence.plain.directories` in `nixos/core/impermanence.nix`), reserved strictly for what the session needs before unlock (e.g. yami's look and the welcome mark). |
| **system persistence** | Unencrypted system state under `/persist/system` (`persistence.directories` and `persistence.files`), surviving `tmpfs` root wipes on reboot (`nixos/core/impermanence.nix`). |
| **user data / user cache** | Encrypted user state under `/persist/userdata` (`persistence.data`) and `/persist/usercache` (`persistence.cache`), bind-mounted into `/home/user` only after the data volume is unlocked (`nixos/security/data-lock.nix`). |
| **hostCommon** | Shared NixOS module (`nixos/hosts/main/configuration.nix`) imported by both `main` and `generic` hosts. |
| **hostMain** | Primary workstation configuration (`nixosConfigurations.main`), combining `hostCommon` with `_gpu.nix`, `_main-hardware.nix`, `tryx`, and `virt`. |
| **generic host** | Installer target configuration (`nixosConfigurations.generic` in `nixos/hosts/generic/configuration.nix`), combining `hostCommon` with installer-generated `_machine.nix` and `iwd` Wi-Fi. |
| **yami** | The Wayland desktop shell (`nixos/desktop/yami.nix`, `github:Trendorin/yami`), which also provides the lock screen patched (`yami-data-unlock.patch`) to unlock the data volume. |
| **guest** | Throwaway unprivileged account (`uid 1001`, no password, not in `wheel`) launched from yami's lock screen; its home is wiped on logout (`nixos/security/data-lock.nix`). |
| **mujo-sentry** | Background daemon (`nixos/security/sentry/sentry.nix`) that scores anomalous input or wrong passwords while locked with the data key in RAM, wiping the key at threshold and suspending after 10 minutes idle. |
| **store-verify** | Offline store tamper check (`nixos/security/store-verify.nix`): `mujo-store-sign` hashes and signs bootable closures at install time, and `mujo-store-verify` checks the booted closure in initrd when `store-verify.pub` is present. |
| **lanzaboote** | UEFI Secure Boot loader (`nixos/hosts/main/_boot.nix`) signing kernel/initrd/stub with keys stored on the data volume (`/var/lib/sbctl`); managed via `mujo-secureboot` (`nixos/security/boot.nix`). |
| **hjem** | Home-level file manager (`nixos/core/hjem.nix`, `feel-co/hjem`) used instead of `home-manager`. |
| **importTree** | Custom `flake.nix` helper (`lib.fileset.fileFilter`) that auto-imports `.nix` files under `nixos/` and `modules/wrappers/` unless prefixed with `_`. |
