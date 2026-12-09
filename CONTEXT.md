# Glossary

This glossary defines the core terms, subsystems, and Nix conventions used across the mujō repository. Use it as a quick reference when reading the architecture guides or editing modules.

## At a glance

- **Alphabetical index:** Covers 14 repository-specific terms across storage, boot, session, and flake structure.
- **Linked definitions:** Each entry gives a one-sentence definition and links to the guide that covers it in detail.

## Terms

| Term | Definition | Guide |
| :--- | :--- | :--- |
| **data volume** | The LUKS2-encrypted LVM logical volume `btrfs_vg/data` that holds user data and cache, remaining closed at boot until `mujo-data-unlock` opens it at the yami lock screen. | [storage model](docs/storage-model.md) |
| **generic host** | The installer target configuration (`nixosConfigurations.generic`) combining `hostCommon` with machine-specific installer output and `iwd` Wi-Fi. | [repository guide](docs/repo-guide.md) |
| **guest** | A throwaway unprivileged account (`uid 1001`, no password, not in `wheel`) launched from the yami lock screen whose home directory is wiped on logout. | [storage model](docs/storage-model.md) |
| **hjem** | The home-level file manager (`feel-co/hjem`) used in place of `home-manager`. | [repository guide](docs/repo-guide.md) |
| **hostCommon** | The shared NixOS module imported by both the `main` and `generic` host configurations. | [repository guide](docs/repo-guide.md) |
| **hostMain** | The primary workstation configuration (`nixosConfigurations.main`) combining `hostCommon` with GPU, hardware, `tryx`, and virtualization modules. | [repository guide](docs/repo-guide.md) |
| **importTree** | The custom `flake.nix` helper built on `lib.fileset.fileFilter` that auto-imports `.nix` files under `nixos/` and `modules/wrappers/` unless prefixed with `_`. | [repository guide](docs/repo-guide.md) |
| **lanzaboote** | The UEFI Secure Boot loader that signs the kernel, initrd, and EFI stub using keys stored on the data volume and managed with `mujo-secureboot`. | [physical security](docs/physical-security.md) |
| **mujo-sentry** | A background daemon that scores anomalous input or wrong passwords while locked with the data key in RAM, wiping the key at threshold and suspending after 10 minutes idle. | [physical security](docs/physical-security.md) |
| **plain persistence** | Unencrypted user state under `/persist/userplain` reserved strictly for what the session needs before unlock, such as yami's look and the welcome mark. | [storage model](docs/storage-model.md) |
| **store-verify** | An offline store tamper check where `mujo-store-sign` signs bootable closures at install time and `mujo-store-verify` verifies the booted closure in initrd when `store-verify.pub` is present. | [physical security](docs/physical-security.md) |
| **system persistence** | Unencrypted system state under `/persist/system` that survives `tmpfs` root wipes on reboot. | [storage model](docs/storage-model.md) |
| **user data / user cache** | Encrypted user state under `/persist/userdata` and `/persist/usercache` that is bind-mounted into `/home/user` only after the data volume is unlocked. | [storage model](docs/storage-model.md) |
| **yami** | The Wayland desktop shell (`github:Trendorin/yami`) that also provides the lock screen patched to unlock the data volume. | [repository guide](docs/repo-guide.md) |

## Reference

For the full reading guide and architecture overview, see the [documentation index](docs/README.md).

<details>
<summary>Source locations for glossary terms</summary>

| Term | Primary source |
| :--- | :--- |
| `data volume`, `guest`, `user data / user cache` | `nixos/hosts/main/disko.nix`, `nixos/security/data-lock/data-lock.nix` |
| `plain persistence`, `system persistence` | `nixos/core/impermanence/impermanence.nix` |
| `hostCommon`, `hostMain`, `generic host` | `nixos/hosts/main/configuration.nix`, `nixos/hosts/generic/configuration.nix` |
| `hjem`, `importTree` | `nixos/core/hjem.nix`, `flake.nix` |
| `lanzaboote`, `mujo-sentry`, `store-verify` | `nixos/hosts/main/_boot.nix`, `nixos/security/boot.nix`, `nixos/security/sentry/sentry.nix`, `nixos/security/store-verify/store-verify.nix` |
| `yami` | `nixos/desktop/yami/yami.nix` |

</details>
